# Centralized backup architecture: plan

## Goal

Build a backup system with one controller and two protected Linux machines. The controller decides when backups run, stores every backup, enforces retention, checks repository health, proves that the latest backup restores, and raises an alert when a machine has no recent good backup. A compromised protected machine must not be able to delete or rewrite its own past backups.

The deliverable is a reference implementation: shell scripts, config templates, systemd units, install scripts, an operator runbook, and an automated test suite.

## Defaults chosen instead of questions

1. Operating system. Debian 12 or Ubuntu 24.04 on all three machines, with systemd and OpenSSH.
2. Backup engine. BorgBackup 1.2.x from the distro packages. Borg 2 is not used because it is not a stable release.
3. Host names. `backup-ctl` (controller), `web01` and `db01` (protected machines). All names come from config, so these are examples only.
4. Scope of data. Each protected machine lists its own paths in its config. The default is `/etc /home /root /var/lib/backup`. Database dumps run through an optional pre-backup hook.
5. Schedule and retention. One nightly run at 01:30. Keep 7 daily, 4 weekly and 6 monthly archives. An hourly status check alerts when the newest good backup is older than 26 hours.
6. Alerting. A configurable `ALERT_CMD` receives the alert text as one argument. When it is unset, alerts go to stderr, which systemd writes to the journal.
7. Test environment. This Windows machine has no Docker, WSL, borg or shellcheck. Tests run in Git Bash with stub `borg`, `ssh` and `flock` commands. A run against real Linux machines is out of reach here and is reported as not done.

## Constraints

- No secrets in the repository. Install scripts generate passphrases and SSH keys on the target machines.
- Every script uses bash with `set -euo pipefail`, LF line endings, and no dependencies beyond coreutils, OpenSSH, borg and util-linux.
- Every path a test needs to change is set from a config file or an environment variable, so tests run in a temporary directory without root.

## Architecture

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

One nightly backup of one machine runs in this order:

1. The controller timer starts `backup-ctl run-all`. For each host in `hosts.conf`, `backup-ctl` opens SSH to the host as root with the trigger key.
2. The host's `authorized_keys` entry forces the command `/usr/local/sbin/backup-run`, so the key cannot run anything else. The `from=` option limits it to the controller's address.
3. `backup-run` runs the optional pre-hook, writes a fresh canary file, and runs `borg create` to `ssh://borg@backup-ctl/srv/borg/<host>` with the host's own borg key.
4. On the controller, the `borg` user's `authorized_keys` entry forces `borg serve --append-only --restrict-to-repository /srv/borg/<host>`. The host can add archives to its own repository and can touch nothing else.
5. `backup-run` prints two protocol lines on stdout: `ARCHIVE <name>` and `CANARY <sha256> <path>`. `backup-ctl` records them with the success time in its state directory.
6. `backup-ctl` prunes and compacts that host's repository locally, as the `borg` user, after a tamper guard passes.

Weekly, `backup-ctl check-all` runs `borg check` on each repository and extracts the canary file from the newest archive. The run passes only when the extracted file's SHA-256 equals the hash recorded at backup time. This is the automated restore test.

## Components

| Component | Location | What it does |
|---|---|---|
| `backup-run` | `client/sbin/backup-run` | Runs on a protected machine when the controller triggers it. Loads `client.conf`, takes a lock, runs the pre-hook, writes the canary, runs `borg create`, prints the protocol lines, and maps borg's exit code to 0 (ok), 1 (warning) or 2 (error). |
| `client.conf.example` | `client/etc/backup/client.conf.example` | Template for the protected machine: host name, repository URL, paths, excludes, compression, pre-hook, canary path, lock path. |
| `backup-ctl` | `controller/sbin/backup-ctl` | Runs on the controller. Subcommands: `run <host>`, `run-all`, `prune <host>`, `check <host>`, `check-all`, `status`. Writes state files and calls `ALERT_CMD` on failure. |
| `controller.conf.example`, `hosts.conf.example` | `controller/etc/backup-ctl/` | Controller settings (repository base, state directory, trigger key, retention, max age, alert command, timeout) and the host list (`<name> <ssh_target>` per line). |
| systemd units | `controller/systemd/` | Three oneshot services with timers: nightly `run-all`, weekly `check-all`, hourly `status`. They run as the `borg` user with filesystem hardening. |
| `install-client.sh` | `client/install-client.sh` | Installs `backup-run` and config, generates the passphrase and borg SSH key, and adds the restricted trigger key to root's `authorized_keys`. Idempotent. Supports `DESTDIR` for tests. |
| `install-controller.sh` | `controller/install-controller.sh` | Installs `backup-ctl`, config and units, creates directories and the trigger key. Its `add-host` subcommand registers a host: restricted `authorized_keys` line, passphrase copy, `borg init`, key export for escrow. Idempotent. Supports `DESTDIR` for tests. |
| Runbook | `README.md` | Install order, adding a host, restoring files, key escrow, and what to do for each alert. |
| Docker lab | `lab/` | Three Debian 12 containers (`backup-ctl`, `web01`, `db01`) with real borg and sshd on fixed IPs. `lab/run-e2e.sh` runs the real install scripts and checks backup, status, check, restore and the tamper guard against a client-side delete. Needs Docker; never run on this machine. |
| Test suite | `tests/` | A small bash runner, assertion helpers, stub commands, and one test file per component plus one cross-component test. |

## Tech choices

- BorgBackup 1.2: deduplication, compression, authenticated encryption and server-side append-only mode in one packaged tool.
- `repokey-blake2` encryption: the key lives in the repository and is exported to an escrow file, and BLAKE2b is faster than SHA-256 on most CPUs.
- Push over SSH with forced commands: no listening agent on any machine, and each key can run exactly one command.
- Controller-triggered runs instead of client timers: one schedule, one place that sees every exit code.
- Prune on the controller instead of the client: the client has only append-only access, so it cannot delete archives.
- Plain bash: present on every target, and the logic is short enough that a larger language adds no value.
- systemd timers: `Persistent=true` catches runs missed while the controller was off, and the journal stores the logs.
- `flock` for locking: it releases the lock when the process dies, so a crash leaves no stale lock.
- Stub-based bash tests: the only option on this machine, and they verify the control flow, the protocol and the generated files.

## Risks and mitigations

1. The controller holds every passphrase, because prune and check need them. A controller compromise exposes all backup data. Mitigation: passphrases sit in a `0700` directory owned by `borg`, the controller accepts no inbound login except the forced `borg serve` keys, and the runbook requires an offline copy of each exported key and passphrase.
2. Append-only mode stores a delete issued by a compromised client as a pending transaction. A later prune on the controller commits it. Mitigation: `backup-ctl prune` records the archive names after each prune and refuses to prune when any recorded name is missing. A count check is not enough, because one new archive can hide one deleted archive. It then alerts and tells the operator to inspect the repository transaction log.
3. The trigger key gives the controller a root command on each client. Mitigation: `restrict`, `from=` and a forced command limit it to running `backup-run`, which ignores `SSH_ORIGINAL_COMMAND`.
4. A pre-hook failure, such as a failed database dump, could produce a backup with stale data. Mitigation: `backup-run` stops with exit code 2 when the pre-hook fails.
5. A crash of `backup-ctl` could skip the alert. Mitigation: the hourly `status` timer alerts on any host whose last good backup is older than `MAX_AGE_HOURS`, whatever the cause.
6. Root login over SSH must allow forced commands. Mitigation: the client installer prints the required `PermitRootLogin forced-commands-only` setting and warns when `sshd -T` reports `no`. It does not edit `sshd_config`.
7. Tests use stubs, so they do not prove borg's real behavior. Mitigation: the Docker lab in `lab/` runs the real scripts with real borg and sshd. It could not run on this machine, so its result is unverified until the user runs it.

## How success is measured

1. `bash tests/run-tests.sh` exits 0 and every test file reports PASS.
2. `bash -n` passes on every script, and no file under `client/`, `controller/` or `tests/` contains a CR character.
3. The tests show each of these behaviors:
   - `backup-run` prints `ARCHIVE` and `CANARY` lines and exits 0 when borg succeeds, 1 when borg warns, 2 when borg fails or the pre-hook fails.
   - `backup-run` refuses a config that is writable by group or others, has no paths, or puts the canary outside the backup paths.
   - `backup-ctl run` records state on success and calls `ALERT_CMD` on failure. `run-all` continues past a failed host and exits non-zero.
   - `backup-ctl prune` refuses and alerts when an archive recorded at the last prune is missing.
   - `backup-ctl check` fails when the restored canary hash differs from the recorded hash.
   - `backup-ctl status` exits non-zero for a stale or never-backed-up host.
   - `backup-ctl` rejects host names that do not match `^[a-z0-9][a-z0-9-]{0,62}$`.
   - The install scripts produce `authorized_keys` lines with `restrict`, `from=` and the forced command, set `0600`/`0700` permissions on secrets, and are idempotent.
   - A cross-component test runs `backup-ctl run` against the real `backup-run` through the stub `ssh` and checks the recorded state.
4. No secret, password or private key appears in the repository.
5. REVIEW.md has no open issues.
