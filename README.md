# Centralized backup system

## Overview

The controller starts one backup per protected machine each night over SSH. Each machine writes to its own borg repository on the controller. The controller also prunes, checks and reports on those repositories.

A protected machine can add archives to its repository. Its key is append-only, so it cannot remove archives directly. Prune on the controller commits pending deletes, so the tamper guard in the Tamper guard section matters.

### Architecture

```
                 backup-ctl (controller)
   +----------------------------------------------------+
   | systemd timers -> backup-ctl run-all | check-all |  |
   |                   status                           |
   | /srv/borg/web01   /srv/borg/db01  (borg repos)     |
   | /var/lib/backup-ctl  (state: last success, canary) |
   +----------------------------------------------------+
        | 1. ssh trigger key            ^ 2. borg over ssh
        |    (forced command:           |    (forced command:
        |     backup-run)               |     borg serve --append-only
        v                               |     --restrict-to-repository)
   +-----------+                   +-----------+
   |  web01    |                   |   db01    |
   | backup-run|                   | backup-run|
   +-----------+                   +-----------+
```

## Run it on your PC

This section installs the tools, downloads the code, runs the test suite and starts the Docker lab. The lab gives you three Linux machines on your PC, so you need no real servers. The repository is private, so you must sign in to GitHub with the account that owns it or has been invited to it.

### Step 1. Install the tools

You need Git, the GitHub CLI and Docker. On Windows, Git for Windows also installs Git Bash, which runs the scripts.

On Windows, open PowerShell as administrator and run:

```powershell
wsl --install
winget install --id Git.Git -e
winget install --id GitHub.cli -e
winget install --id Docker.DockerDesktop -e
```

Restart the PC after `wsl --install`. Then start Docker Desktop from the Start menu and wait until it shows "Engine running".

On Debian or Ubuntu, run:

```bash
sudo apt update
sudo apt install -y git gh docker.io docker-compose-v2
sudo usermod -aG docker "$USER"
```

Log out and back in, so your user can run `docker` without sudo. If your release has no `docker-compose-v2` package, install Docker Engine from docs.docker.com/engine/install instead.

On macOS, run:

```bash
brew install git gh
brew install --cask docker
```

Then start Docker Desktop from Applications.

### Step 2. Check the tools

Open Git Bash on Windows, or a terminal on Linux or macOS. Run each command. Each one must print a version, not an error.

```bash
git --version
gh --version
docker --version
docker compose version
```

### Step 3. Download the code

Sign in to GitHub once, then clone the repository:

```bash
gh auth login
gh repo clone r0shan-jha/centralized-backup
cd centralized-backup
```

`gh auth login` asks a few questions. Choose GitHub.com, HTTPS, and login with a web browser.

### Step 4. Run the test suite

The test suite needs only bash. It uses stub commands, so it runs without Docker, borg or root.

```bash
bash tests/run-tests.sh
```

The last line must read `6 passed, 0 failed`, and the command exits 0.

### Step 5. Run the Docker lab

The lab builds one Debian 12 image and starts three containers: `backup-ctl`, `web01` and `db01`. It runs the real install scripts, takes real borg backups, restores a file and tests the tamper guard. The first run downloads the Debian image and packages, so it takes longer than later runs.

```bash
bash lab/run-e2e.sh
```

Each check prints a `PASS:` or `FAIL:` line. The script exits 0 when every check passes and 1 when any check fails. The "Docker lab" section below lists every check.

### Step 6. Look around inside the lab

The containers keep running after the script ends. These commands run from the project root.

Show the backup status of both machines:

```bash
docker compose -f lab/docker-compose.yml exec -u borg backup-ctl backup-ctl status
```

Take a new backup of `web01`:

```bash
docker compose -f lab/docker-compose.yml exec -u borg backup-ctl backup-ctl run web01
```

List the archives in the `web01` repository:

```bash
docker compose -f lab/docker-compose.yml exec -u borg backup-ctl bash -c 'BORG_PASSCOMMAND="cat /etc/backup-ctl/passphrases/web01" borg list /srv/borg/web01'
```

Open a shell on the controller:

```bash
docker compose -f lab/docker-compose.yml exec backup-ctl bash
```

Type `exit` to leave the shell.

### Step 7. Stop the lab

This command stops the containers and deletes their volumes, so every backup in the lab is removed:

```bash
bash lab/run-e2e.sh down
```

Run Step 5 again to start a fresh lab.

### Problems

| Problem | Fix |
|---|---|
| `docker: command not found` or `Cannot connect to the Docker daemon` | Start Docker Desktop and wait for "Engine running". On Linux, run `sudo systemctl start docker`. |
| `permission denied` on `/var/run/docker.sock` on Linux | Run `sudo usermod -aG docker "$USER"`, then log out and back in. |
| `bash: $'\r': command not found` | Git changed the line endings. Run `git config core.autocrlf false`, delete the folder and clone again. |
| Borg logins fail with `Permission denied` on the controller | Run `docker compose -f lab/docker-compose.yml exec backup-ctl usermod -p '*' borg`, then run Step 5 again. |
| The network `172.30.0.0/24` overlaps an existing network | Change the subnet and the three addresses in `lab/docker-compose.yml`, and the addresses at the top of `lab/run-e2e.sh`. |

The rest of this file is the runbook for installing the system on real Linux machines.

## Requirements

- Debian 12 or Ubuntu 24.04 on all three machines: the controller and the protected machines.
- Install BorgBackup on all three machines with `apt install borgbackup`.
- OpenSSH on all three machines. The protected machines need `ssh-keygen` and `sshd`. The controller needs `sshd` for `borg serve`.
- systemd, for the three timers and their services.
- Root access on each machine to run the install scripts.
- On the controller, keep `UsePAM yes` in `/etc/ssh/sshd_config`. This is the Debian default. The `borg` system user has a locked password, so the controller's sshd needs this setting.

The examples in this runbook use `backup-ctl` for the controller, `web01` and `db01` for the protected machines, `10.0.0.10` for the controller, and `10.0.0.11` and `10.0.0.12` for the protected machines. Replace them with your own names and addresses.

## Install order

Run these steps in order for each protected machine. Steps (a) and (b) run once.

### (a) Install the controller

On the controller, as root, from the `controller` directory of this repository:

```
./install-controller.sh install
```

The command creates the `borg` system user, installs `backup-ctl`, the units and the trigger key. It enables the three timers:

- `backup-ctl-run.timer` runs `backup-ctl run-all` nightly at 01:30.
- `backup-ctl-check.timer` runs `backup-ctl check-all` weekly on Sunday at 05:00.
- `backup-ctl-status.timer` runs `backup-ctl status` hourly.

The command prints `Controller installed.` and the path of the trigger public key. Edit `/etc/backup-ctl/controller.conf` only to change settings, such as `ALERT_CMD`.

### (b) Copy the trigger public key to each protected machine

Copy `/etc/backup-ctl/id_trigger.pub` from the controller to each protected machine. Use a method you trust, for example `scp`. The file holds only the public key. The examples below use `/root/id_trigger.pub`.

### (c) Install each protected machine

On each protected machine, as root, from the `client` directory of this repository:

```
./install-client.sh web01 backup-ctl 10.0.0.10 /root/id_trigger.pub
```

The arguments are the host name, the controller host name, the controller IP address and the trigger public key file. The controller host name must resolve from the protected machine, because the borg repository URL uses it.

The installer writes `/etc/backup/client.conf`, creates `/etc/backup/passphrase` and `/etc/backup/id_borg`, and adds the trigger key to the root `authorized_keys` file. That key has `from=` set to the controller IP address and runs only `/usr/local/sbin/backup-run`.

The installer does not edit `/etc/ssh/sshd_config`. Set the root login policy yourself. Open `/etc/ssh/sshd_config` and set:

```
PermitRootLogin forced-commands-only
```

Reload sshd, then check the setting:

```
systemctl reload sshd
sshd -T | grep -i '^permitrootlogin'
```

The `sshd -T` output must show `permitrootlogin forced-commands-only`.

### (d) Copy the host keys to the controller

On the protected machine, copy `/etc/backup/id_borg.pub` and `/etc/backup/passphrase` to the controller. Put them in a directory that only root can read. Create the directory first:

```
mkdir -m 0700 -p /root/transfer/web01
```

Copy both files into that directory with a method you trust.

### (e) Register the host on the controller

On the controller, as root:

```
./install-controller.sh add-host web01 root@10.0.0.11 10.0.0.11 /root/transfer/web01/id_borg.pub /root/transfer/web01/passphrase
```

The arguments are the host name, the SSH target, the client IP address, the client borg public key file and the passphrase file. The command does the following:

- Adds `web01 root@10.0.0.11` to `/etc/backup-ctl/hosts.conf`.
- Adds a restricted key to the `borg` user's `authorized_keys`. The key allows only `borg serve --append-only` on `/srv/borg/web01`, from the client IP address.
- Copies the passphrase to `/etc/backup-ctl/passphrases/web01`.
- Creates the repository at `/srv/borg/web01`.
- Exports the repository key to `/etc/backup-ctl/keys/web01.key`.

Delete the transfer copy of the passphrase:

```
rm /root/transfer/web01/passphrase
```

The controller keeps its own copy at `/etc/backup-ctl/passphrases/web01`. Escrow both files as described in the Key escrow section before you rely on the backups.

### (f) First run

On the controller, run the first backup and check the result:

```
sudo -u borg backup-ctl run web01
sudo -u borg backup-ctl status
```

`run` exits 0 when the backup succeeds, including a borg warning. It exits 1 on a failure. The status output for a healthy host looks like this:

```
web01 OK age=0h archive=web01-<timestamp>
```

`status` exits 1 when any host prints `NEVER` or `STALE`.

Repeat steps (c) to (f) for each protected machine, such as `db01`.

## Restoring files

Restores run on the controller. The archive and the passphrase stay on the controller. The protected machine is not needed until the copy-back step.

1. List the archives in the repository. Run this as the `borg` user, because only that user can read the passphrase file:

   ```
   sudo -u borg env BORG_PASSCOMMAND="cat /etc/backup-ctl/passphrases/web01" borg list /srv/borg/web01
   ```

   Note the archive name you need, for example `web01-2026-12-06T013000Z`.

2. Create an empty scratch directory owned by `borg`, then change into it as root. `borg extract` writes relative to the current directory, and `sudo` keeps that directory:

   ```
   mkdir -m 0700 /var/tmp/restore-web01
   chown borg:borg /var/tmp/restore-web01
   cd /var/tmp/restore-web01
   ```

3. Extract the files. Borg stores paths without the leading slash, so name the path without it. This example extracts `/etc/hosts`:

   ```
   sudo -u borg env BORG_PASSCOMMAND="cat /etc/backup-ctl/passphrases/web01" borg extract /srv/borg/web01::web01-2026-12-06T013000Z etc/hosts
   ```

   The file is written to `/var/tmp/restore-web01/etc/hosts`.

4. Copy the files back to the protected machine. Root login on a protected machine accepts only the forced command, so copying to `root@web01` fails. Copy the files with an administrative account on that machine, for example into `/tmp/restore`. Then move them into place with `sudo`.

   Files extracted as the `borg` user do not keep their original owners. Set owners and modes on the protected machine after you move them.

5. Delete the scratch directory when the restore is complete. It contains the restored files, which can include secrets:

   ```
   rm -rf /var/tmp/restore-web01
   ```

## Key escrow

The controller holds two files for each host:

- `/etc/backup-ctl/keys/<host>.key` is the exported repository key. `add-host` writes it.
- `/etc/backup-ctl/passphrases/<host>` is the repository passphrase.

Copy both files to offline storage away from the controller. Keep them together. The passphrase is required to open the repository. The repository also stores its own key, so the key file is a second copy of it. Keep the key file with the passphrase in case the repository key data is damaged.

The protected machine also holds the passphrase in `/etc/backup/passphrase`. Anyone who reads that file can open the host's repository.

## Alerts

`backup-ctl` prints each alert to stderr as `ALERT: backup-ctl: <text>`. When `ALERT_CMD` is set, it runs `ALERT_CMD` with `backup-ctl: <text>` as its only argument.

Placeholders: `<host>` is the host name, `<rc>` is the exit code, `<name>` is the host name from the hosts file, `<archive>` is an archive name.

| Alert text | Operator response |
|---|---|
| `invalid line in hosts file for '<name>'` | Open `/etc/backup-ctl/hosts.conf`. Each line needs a name that matches `^[a-z0-9][a-z0-9-]{0,62}$`, then one SSH target that does not start with a dash. Fix the line, then run `status`. |
| `could not get the lock on /var/lib/backup-ctl/backup-ctl.lock` | Another `backup-ctl` command held the lock for an hour. Find the running process and wait for it to finish. Stop it only when it is stuck. |
| `cannot write state file /var/lib/backup-ctl/<host>.<suffix>` | `backup-ctl` could not write its state. Check that `/var/lib/backup-ctl` is writable by the `borg` user. Run the failed command again after the fix. |
| `borg list failed on <host>` | Before pruning, `backup-ctl` could not list the repository. Check the repository path and `/etc/backup-ctl/passphrases/<host>`. Use the list command from the Restoring files section to test. Run the command again after the fix. |
| `archives missing on <host> since last prune: <archive names>; inspect the repository transaction log before pruning` | The tamper guard fired. Archives recorded at the last prune are gone. Do not prune. Follow the Tamper guard section. |
| `borg prune failed on <host>` | Read the borg error in the journal of the failed unit. Fix the cause, then run `sudo -u borg backup-ctl prune <host>`. |
| `borg compact failed on <host>` | Read the borg error in the journal of the failed unit. Fix the cause, then run `sudo -u borg backup-ctl prune <host>`. |
| `borg list failed on <host> after prune` | The repository could not be listed after the prune. Check the repository and the passphrase file. The archive record is not updated until the next successful prune. |
| `backup of <host> failed with exit code <rc>` | The trigger failed. Exit code 124 means `TRIGGER_TIMEOUT` expired. Exit code 255 means SSH failed to connect or to authenticate. Exit code 2 means `backup-run` stopped, for example on a failed pre-hook or a borg error. Read the journal of `backup-ctl-run.service`, fix the cause, then run `sudo -u borg backup-ctl run <host>`. |
| `protocol error from <host>: expected one valid ARCHIVE line and one valid CANARY line` | The output from `backup-run` did not match the protocol. Check that the protected machine runs the `backup-run` that `install-client.sh` installed. An archive may exist without a recorded state. Check it with `borg list` as in the Restoring files section. Run `backup-ctl run` again after the fix. |
| `borg check failed on <host>` | The repository failed `borg check`. Read the borg output in the journal. Do not prune. Copy the repository before any repair. |
| `no recorded archive or canary for <host>; run a backup first` | No successful run is recorded for the host. Run `sudo -u borg backup-ctl run <host>`. |
| `canary state for <host> is malformed` | The recorded canary in `/var/lib/backup-ctl/<host>.canary` is not a 64-character hash and an absolute path. Run a backup to write it again. If the file is malformed again after a run, follow the Tamper guard section. |
| `canary extract failed on <host>` | borg could not extract the canary from the recorded archive. Check the archive with `borg list`, as in the Restoring files section. Check that the `borg` user can read the passphrase file. Then run `sudo -u borg backup-ctl check <host>`. |
| `canary mismatch on <host> in archive <archive>` | The canary in the archive does not match the hash recorded at backup time. Treat this as possible tampering or corruption. Do not prune. Follow the Tamper guard section. |
| `<host> has never had a successful backup` | Run `sudo -u borg backup-ctl run <host>`. If the run fails, follow the alerts that the run prints. |
| `last good backup of <host> is <age>h old (limit <MAX_AGE_HOURS>h)` | The newest successful run is older than `MAX_AGE_HOURS`. Run `sudo -u borg backup-ctl run <host>`. If the nightly run failed, read the journal of `backup-ctl-run.service`. |

Log lines that do not start with `ALERT:` do not call `ALERT_CMD`. Examples are `warning: borg reported a warning on <host>` and `check ok for <host>`.

## Tamper guard

The guard protects the archives from deletes that a compromised protected machine sends. Append-only mode records such a delete as a pending transaction. A later prune on the controller commits it.

What the guard does:

1. After each successful backup, and before each prune, `backup-ctl` lists the archive names with `borg list --short`.
2. It compares the list with `/var/lib/backup-ctl/<host>.archives`. That file holds the archive names that remained after the last successful prune.
3. If any recorded name is missing, `backup-ctl` raises the `archives missing` alert, does not prune that host, and exits 1.
4. The first prune for a new host has no recorded list, so the check does not run then.

The guard checks names only. It does not read archive contents. It does not detect a change inside an archive. The canary check in `backup-ctl check` covers that case.

Procedure when the `archives missing` alert appears:

1. Do not run `backup-ctl prune` for this host. The nightly `run-all` also prunes, and the guard alerts again on each run until the list is fixed.
2. Inspect the repository transaction log at `/srv/borg/<host>/transactions`. Confirm which archives the log shows as deleted.
3. If the deletes are expected, for example because you removed the archives yourself on the controller, delete `/var/lib/backup-ctl/<host>.archives`. The next prune writes a new list. Do this only after step 2.
4. If the deletes are not expected:
   1. On a clean machine that the protected machine cannot reach, use the escrowed passphrase and key file to open the repository. Extract the archives you need.
   2. Rotate the SSH key that the protected machine uses to write to the repository. The scripts have no rotation command, so use these manual steps:
      1. On the controller, remove the line in `/var/lib/borg/.ssh/authorized_keys` that contains `/srv/borg/<host>` and the old key. Remove it before the next step, because the old key still works until its line is removed.
      2. On the protected machine, as root, delete `/etc/backup/id_borg` and `/etc/backup/id_borg.pub`. Run `install-client.sh` again with the same four arguments as step (c). It creates a new key and keeps the existing configuration, passphrase and trigger key.
      3. Copy the new `/etc/backup/id_borg.pub` and `/etc/backup/passphrase` to the controller, as in step (d).
      4. Run `add-host` again with the same host name, SSH target and client IP. Use the new public key file and the copied passphrase. The command adds the new key line and leaves the repository and passphrase unchanged. Delete the copied passphrase afterwards.
      5. Run `sudo -u borg backup-ctl run <host>` and check the result.
   3. Rotating the SSH key does not change the passphrase. If the protected machine was compromised, the passphrase on it still opens the repository. The scripts have no passphrase rotation.

## Manual end-to-end checklist for real machines

The test suite does not run these steps. Run them on real Debian 12 or Ubuntu 24.04 machines before you rely on the backups.

- [ ] Install the controller with `./install-controller.sh install`. The output ends with `Controller installed.`
- [ ] Install each protected machine with `install-client.sh`. Set `PermitRootLogin forced-commands-only`, reload sshd, and check with `sshd -T`.
- [ ] Register each host with `add-host`. Delete the transfer copy of the passphrase. Escrow the key file and the passphrase.
- [ ] Run `sudo -u borg backup-ctl run web01`. Expected result: exit code 0.
- [ ] Run `sudo -u borg backup-ctl status`. Expected result: `web01 OK` and exit code 0.
- [ ] Run `sudo -u borg backup-ctl check web01`. Expected result: `check ok for web01` and exit code 0.
- [ ] Restore one file as described in the Restoring files section. Compare the restored file with the original using `sha256sum` on both machines.
- [ ] Stale test: start `sudo -u borg backup-ctl run web01`, then stop it before it finishes. Wait until `MAX_AGE_HOURS` (26 by default) has passed since the last successful run. Run `sudo -u borg backup-ctl status`. Expected result: `web01 STALE` and exit code 1. Do not shorten `MAX_AGE_HOURS` for this test, because a short limit makes the result independent of the interrupted run.
- [ ] Append-only test:
  1. Stop the nightly timer for the test, with `systemctl stop backup-ctl-run.timer`.
  2. Make sure the host has at least one archive. Run `sudo -u borg backup-ctl run web01` if needed.
  3. On the protected machine, as root, load the client settings and list the archives:

     ```
     sudo bash -c '. /etc/backup/client.conf; export BORG_REPO BORG_PASSCOMMAND BORG_RSH; borg list'
     ```

  4. Try to delete one archive, a throwaway one, from the protected machine:

     ```
     sudo bash -c '. /etc/backup/client.conf; export BORG_REPO BORG_PASSCOMMAND BORG_RSH; borg delete ::<throwaway-archive>'
     ```

  5. On the controller, list the archives:

     ```
     sudo -u borg env BORG_PASSCOMMAND="cat /etc/backup-ctl/passphrases/web01" borg list /srv/borg/web01
     ```

     Expected result: the archive may no longer appear in the list. Append-only mode records the delete in the repository instead of removing data. The archive can still be recovered from the transaction log at `/srv/borg/<host>/transactions` until a prune or compact runs on the controller.
  6. Run `sudo -u borg backup-ctl prune web01`. Expected result: exit code 1 and the alert `archives missing on web01 since last prune: ...`. This is the tamper guard. Follow the Tamper guard section, then start the timer again with `systemctl start backup-ctl-run.timer`.

  This behavior has not been confirmed on real machines. The Docker lab checks it.

## Docker lab

The Docker lab runs three Debian 12 containers with real borg and sshd. The containers are `backup-ctl` at 172.30.0.10, `web01` at 172.30.0.11 and `db01` at 172.30.0.12. The real install scripts set up all three.

Docker Engine with the compose plugin runs the lab on Linux. Docker Desktop runs it on Windows or macOS. Windows needs WSL 2, and the script must run from Git Bash on Windows. Docker Desktop is free for personal use, education, non-commercial open source, and companies under 250 employees and under $10 million revenue. Larger companies need a paid subscription. Check docker.com/pricing for current terms. Docker Engine on Linux is free. Podman is free too, but the script calls `docker compose`, so Podman works only if it provides that command.

Run the lab from the project root:

```
bash lab/run-e2e.sh
```

Stop the lab and remove its containers and volumes:

```
bash lab/run-e2e.sh down
```

The script checks these results. Each item matches one PASS line in `lab/run-e2e.sh`.

- sshd answers in `backup-ctl`, `web01` and `db01`.
- The trigger public key is copied to the clients.
- `backup-ctl run` exits 0 for `web01` and for `db01`.
- `backup-ctl status` exits 0.
- Status reports `web01 OK` and `db01 OK`.
- `backup-ctl check web01` exits 0.
- The restored `etc/lab-test.txt` has the same SHA-256 hash as the file on `web01`.
- `backup-ctl prune web01` exits 1 after a client-side `borg delete`.
- The prune stderr contains `archives missing on web01`.

The lab has these limits. The containers run no systemd, so the timers do not run. The installer prints a note and skips them. The stale test is not covered. The lab has not been run yet.

If borg logins fail with `Permission denied` on the controller, run `docker compose -f lab/docker-compose.yml exec backup-ctl usermod -p '*' borg` and run the lab again.

## Running the tests

Run the test suite from the project root:

```
bash tests/run-tests.sh
```

The runner checks line endings and syntax, then runs each `tests/test_*.sh` file. It exits 0 when all checks pass. The tests run without root.

The tests use stub commands in `tests/stubs/`: `borg`, `ssh`, `flock`, `stat` and `chmod`. The stubs check the control flow, the protocol lines and the generated files. They do not test how borg behaves. Run the manual checklist above on real machines for that.
