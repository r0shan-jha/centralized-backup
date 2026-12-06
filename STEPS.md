# Steps

Read PLAN.md first. All paths are relative to the project root. All files use LF line endings. All scripts are bash with `set -euo pipefail` (test files use `set -u` only, so a failed assertion does not stop the file).

## Execution order

| Group | Steps | Runs in parallel |
|---|---|---|
| A | S1 | no |
| B | S2, S3, S4 | yes, after S1 |
| C | S5, S6 | yes, after S2, S3, S4 |
| D | S7 | after S5 |

No two steps in one group edit the same file.

## Status

| Step | Model | Status |
|---|---|---|
| S1 test harness and stubs | Haiku | done |
| S2 backup-run | Sonnet | done |
| S3 backup-ctl | Sonnet | done |
| S4 systemd units | Haiku | done |
| S5 install scripts | Sonnet | done |
| S6 integration test | Sonnet | done |
| S7 runbook | Haiku | done |

## Shared contracts

### Protocol between backup-run and backup-ctl

- `backup-run` prints exactly two lines on stdout on success or warning, and nothing else on stdout:
  - `ARCHIVE <archive_name>`
  - `CANARY <sha256_hex> <absolute_canary_path>`
- All logs go to stderr.
- Exit codes: 0 ok, 1 borg warning (archive was still written), 2 error.
- Archive name: `<BACKUP_HOST>-<UTC time as %Y-%m-%dT%H%M%SZ>`.

### Host name rule

`^[a-z0-9][a-z0-9-]{0,62}$`. Every script that takes a host name rejects others with exit code 2.

### Controller state files in `$STATE_DIR`

Each is written atomically (write to `<file>.tmp`, then `mv`).

- `<host>.last_success`: epoch seconds of the last run that exited 0 or 1.
- `<host>.last_archive`: archive name from that run.
- `<host>.canary`: `<sha256> <path>` from that run.
- `<host>.last_rc`: exit code of the last run, written on every run.
- `<host>.archives`: sorted archive names after the last successful prune, one per line. (Changed from `archive_count` by review issue R1.)

### Config placeholders

`client/etc/backup/client.conf.example` contains the literal tokens `@HOST@` and `@CONTROLLER@`. `install-client.sh` replaces them with sed.

### Test stubs (`tests/stubs/`)

Every stub appends one line to `$STUB_LOG` when that variable is set.

- `borg`: logs `borg <args>`, and logs `BORG_REPO=<v> BORG_PASSCOMMAND=<v> BORG_RSH=<v>` to `$STUB_LOG.env`. The subcommand is the first argument that does not start with `-`. Exit code is `$STUB_BORG_RC_<subcommand>` if set, else `$STUB_BORG_RC`, else 0. For `list`, it prints the file `$STUB_BORG_LIST_FILE` if set. For `extract`, it prints the file `$STUB_BORG_EXTRACT_FILE` if set. For `init`, it runs `mkdir -p` on its last argument. For `key`, if the args are `key export <repo> <file>`, it writes `stub-key` to `<file>`.
- `ssh`: logs `ssh <args>`. If `$STUB_SSH_EXEC` is set, it runs `bash -c "$STUB_SSH_EXEC"` and exits with that exit code. Otherwise it prints `$STUB_SSH_OUTPUT` (when non-empty) and exits `$STUB_SSH_RC` (default 0).
- `flock`: logs `flock <args>`, exits `$STUB_FLOCK_RC` (default 0).
- `stat`: if `$STUB_STAT_MODE` is set and the args are `-c %a <file>`, prints `$STUB_STAT_MODE`. Otherwise runs `/usr/bin/stat "$@"`.
- `chmod`: logs `chmod <args>`, then runs `/usr/bin/chmod "$@"` and ignores its exit code.

Scripts call `stat`, `chmod`, `flock`, `ssh` and `borg` through `PATH`, never by absolute path.

---

## S1. Test harness and stubs

- Model: Haiku. Depends on: nothing.
- Files: `tests/run-tests.sh`, `tests/lib/assert.sh`, `tests/stubs/{borg,ssh,flock,stat,chmod}`, `tests/test_harness.sh`.
- Work:
  1. Write the five stubs exactly as in "Test stubs" above.
  2. `tests/lib/assert.sh` defines:
     - `REPO_ROOT` (absolute project root), `TEST_FAILURES=0`.
     - `test_setup`: creates `TEST_TMP` with `mktemp -d`, exports `PATH="$REPO_ROOT/tests/stubs:$PATH"`, `STUB_LOG="$TEST_TMP/stub.log"`, `STUB_STAT_MODE=600`, and unsets every other `STUB_*` variable.
     - `assert_eq <expected> <actual> <msg>`, `assert_rc <expected> <actual> <msg>`, `assert_contains <haystack> <needle> <msg>`, `assert_not_contains <haystack> <needle> <msg>`, `assert_file_exists <path> <msg>`, `assert_file_contains <path> <needle> <msg>`, `assert_line_count <path> <needle> <count> <msg>` (number of lines containing the fixed string).
     - On failure each prints `FAIL: <msg>` plus expected and actual to stderr and increments `TEST_FAILURES`.
     - `test_finish`: removes `TEST_TMP`, prints `PASS <test file name>` or `FAIL <test file name> (<n> failures)`, exits 0 or 1.
  3. `tests/run-tests.sh`:
     - Lint: runs `bash -n` on every file under `client/`, `controller/` and `tests/` that starts with `#!` and ends in `.sh` or sits in a `sbin/` or `stubs/` directory. Fails when any file under `client/`, `controller/` or `tests/` contains a CR byte. Prints `LINT ok` or the failing files.
     - Runs each `tests/test_*.sh` with `bash` in sorted order and prints a summary line `<n> passed, <m> failed`.
     - Exits 1 if lint or any test failed.
  4. `tests/test_harness.sh` checks each stub's behavior and each assert helper (including that a failing assert increments `TEST_FAILURES`, then resets it).
- Acceptance: `bash tests/run-tests.sh` exits 0 and prints `LINT ok` and `1 passed, 0 failed`.

## S2. backup-run (protected machine)

- Model: Sonnet. Depends on: S1.
- Files: `client/sbin/backup-run`, `client/etc/backup/client.conf.example`, `tests/test_backup_run.sh`.
- Work:
  1. `client.conf.example` is a bash file that sets: `BACKUP_HOST="@HOST@"`, `BORG_REPO="ssh://borg@@CONTROLLER@/srv/borg/@HOST@"`, `BORG_PASSCOMMAND="cat /etc/backup/passphrase"`, `BORG_RSH="ssh -i /etc/backup/id_borg -o BatchMode=yes -o StrictHostKeyChecking=accept-new"`, `BACKUP_PATHS=(/etc /home /root /var/lib/backup)`, `EXCLUDES=('/home/*/.cache' '*.tmp')`, `COMPRESSION="zstd,6"`, `PRE_HOOK=""`, `CANARY_FILE="/var/lib/backup/canary"`, `LOCK_FILE="/run/backup-run.lock"`. Each setting has a one-line comment.
  2. `backup-run`:
     - Reads config from `${BACKUP_CONF:-/etc/backup/client.conf}`. Exits 2 if missing, or if `stat -c %a` shows the group or other write bit.
     - Ignores `SSH_ORIGINAL_COMMAND` and all arguments.
     - Validates: `BACKUP_HOST` matches the host name rule, `BORG_REPO` set, `BACKUP_PATHS` non-empty, `CANARY_FILE` equal to or under one of `BACKUP_PATHS` (path prefix followed by `/`). Exits 2 with a message on failure.
     - Exports `BORG_REPO`, `BORG_PASSCOMMAND`, `BORG_RSH`.
     - Takes `flock -n` on `LOCK_FILE` via fd 9. Exits 2 if the lock is held.
     - Runs `PRE_HOOK` when non-empty. Exits 2 if it fails.
     - Writes the canary file (`mkdir -p` its directory): `backup canary host=<host> time=<UTC ISO> nonce=<16 hex chars from /dev/urandom>`. Computes its sha256 with `sha256sum`.
     - Runs `borg create --stats --compression "$COMPRESSION" --exclude-caches`, one `--exclude <pattern>` per `EXCLUDES` entry, `"::<archive>"`, then the paths. Borg's stdout is redirected to stderr.
     - Borg rc 0: print the two protocol lines, exit 0. Borg rc 1: print them, exit 1. Otherwise exit 2 and print nothing on stdout.
  3. `tests/test_backup_run.sh` covers: success output and exit 0; borg rc 1 gives exit 1 with protocol lines; borg rc 2 gives exit 2 with empty stdout; pre-hook failure gives exit 2 and borg not called; mode `664` and `606` rejected; empty `BACKUP_PATHS` rejected; canary outside paths rejected; bad host name rejected; `--exclude` args present in the logged borg command; the `CANARY` hash equals `sha256sum` of the canary file; `SSH_ORIGINAL_COMMAND="rm -rf /"` has no effect on the logged borg command; lock held (`STUB_FLOCK_RC=1`) gives exit 2.
- Acceptance: `bash tests/run-tests.sh` exits 0 with `test_backup_run.sh` reported PASS.

## S3. backup-ctl (controller)

- Model: Sonnet. Depends on: S1.
- Files: `controller/sbin/backup-ctl`, `controller/etc/backup-ctl/controller.conf.example`, `controller/etc/backup-ctl/hosts.conf.example`, `tests/test_backup_ctl.sh`.
- Work:
  1. `controller.conf.example` sets, with a one-line comment each: `REPO_BASE=/srv/borg`, `STATE_DIR=/var/lib/backup-ctl`, `SSH_KEY=/etc/backup-ctl/id_trigger`, `HOSTS_FILE=/etc/backup-ctl/hosts.conf`, `PASSPHRASE_DIR=/etc/backup-ctl/passphrases`, `KEEP_DAILY=7`, `KEEP_WEEKLY=4`, `KEEP_MONTHLY=6`, `MAX_AGE_HOURS=26`, `TRIGGER_TIMEOUT=14400`, `ALERT_CMD=""`.
  2. `hosts.conf.example`: comment lines explaining the format `<name> <ssh_target>`, then `web01 root@10.0.0.11` and `db01 root@10.0.0.12`.
  3. `backup-ctl`:
     - Reads config from `${BACKUP_CTL_CONF:-/etc/backup-ctl/controller.conf}` with the same missing and permission checks as `backup-run` (exit 1).
     - Usage errors and bad host names exit 2. Unknown hosts (not in `HOSTS_FILE`) exit 2. `HOSTS_FILE` ignores blank lines and lines starting with `#`.
     - `alert <msg>`: prints `ALERT: backup-ctl: <msg>` to stderr, and runs `"$ALERT_CMD" "backup-ctl: <msg>"` when `ALERT_CMD` is non-empty, ignoring its failure.
     - For borg calls on a host: `BORG_PASSCOMMAND="cat $PASSPHRASE_DIR/<host>"`, repository `$REPO_BASE/<host>`.
     - `run`, `run-all`, `prune`, `check` and `check-all` hold `flock -w 3600` on `$STATE_DIR/backup-ctl.lock` via fd 9. `run-all` and `check-all` take the lock once and call the per-host functions without re-locking. `status` takes no lock.
     - `run <host>`: runs `timeout "$TRIGGER_TIMEOUT" ssh -i "$SSH_KEY" -o BatchMode=yes -o ConnectTimeout=30 -o StrictHostKeyChecking=accept-new <target>`, captures stdout. Writes `last_rc`. On rc 0 or 1, requires both protocol lines; if either is missing, it alerts `protocol error` and returns 1. With valid lines it writes `last_success`, `last_archive` and `canary`, logs a warning to stderr when rc is 1, then runs prune. On other rc it alerts with the host and rc and returns 1. Returns 1 if prune failed.
     - `prune <host>`: counts archives with `borg list --short <repo>` (non-empty lines). If `archive_count` exists and the current count is lower, it alerts `archive count dropped from X to Y on <host>; inspect the repository transaction log before pruning` and returns 1. Otherwise runs `borg prune --glob-archives '<host>-*' --keep-daily N --keep-weekly N --keep-monthly N <repo>`, then `borg compact <repo>`, recounts, and writes `archive_count`. Alerts and returns 1 if borg fails.
     - `check <host>`: runs `borg check <repo>`. Then reads `last_archive` and `canary`; if either is missing it alerts and returns 1. Runs `borg extract --stdout <repo>::<archive> <canary path without leading slash>`, hashes the output with `sha256sum`, and alerts `canary mismatch` and returns 1 when it differs from the recorded hash.
     - `run-all` and `check-all`: loop over every host, continue after a failure, exit 1 if any host failed.
     - `status`: prints one line per host: `<host> OK age=<hours>h archive=<name>`, `<host> STALE age=<hours>h archive=<name>`, or `<host> NEVER`. Stale means older than `MAX_AGE_HOURS`. Alerts once per stale or never-backed-up host. Exits 1 if any host is not OK.
     - `STATE_DIR` is created with `mkdir -p` if missing.
  4. `tests/test_backup_ctl.sh` covers: `run` success writes all state files and calls prune and compact; `run` with ssh rc 2 calls `ALERT_CMD` (a test script that appends `$1` to a file) and writes `last_rc` 2 but not `last_success`; `run` with rc 0 and missing `CANARY` line alerts protocol error; `run-all` continues past a failed first host and exits 1; `prune` refuses when the count dropped and borg prune is not called; `prune` writes `archive_count`; `check` passes with a matching canary and fails with a different one; `check` with no state fails; `status` reports OK, STALE and NEVER correctly and exits 1 when one is not OK; host name `../etc` rejected with exit 2; unknown host rejected with exit 2; config with mode `666` rejected.
- Acceptance: `bash tests/run-tests.sh` exits 0 with `test_backup_ctl.sh` reported PASS.

## S4. systemd units

- Model: Haiku. Depends on: S1.
- Files: `controller/systemd/backup-ctl-run.service`, `backup-ctl-run.timer`, `backup-ctl-check.service`, `backup-ctl-check.timer`, `backup-ctl-status.service`, `backup-ctl-status.timer`, `tests/test_units.sh`.
- Work:
  1. Each service: `Type=oneshot`, `User=borg`, `Group=borg`, `ExecStart=/usr/local/sbin/backup-ctl <run-all|check-all|status>`, `Wants=network-online.target` and `After=network-online.target`, `NoNewPrivileges=yes`, `PrivateTmp=yes`, `ProtectSystem=strict`, `ProtectHome=yes`, `ReadWritePaths=/srv/borg /var/lib/backup-ctl /var/lib/borg`, `Nice=10`, `IOSchedulingClass=best-effort`, `IOSchedulingPriority=7`, and a `Description=`.
  2. Timers: run at `OnCalendar=*-*-* 01:30:00` with `RandomizedDelaySec=600`; check at `OnCalendar=Sun *-*-* 05:00:00`; status at `OnCalendar=hourly`. All have `Persistent=true` and `[Install] WantedBy=timers.target`. (Review issue R6: the check and status timers also have `RandomizedDelaySec=600`, accepted.)
  3. `tests/test_units.sh` checks every line listed above with `assert_file_contains`.
- Acceptance: `bash tests/run-tests.sh` exits 0 with `test_units.sh` reported PASS.

## S5. Install scripts

- Model: Sonnet. Depends on: S2, S3, S4.
- Files: `client/install-client.sh`, `controller/install-controller.sh`, `tests/test_install.sh`.
- Work:
  1. Both scripts: `D="${DESTDIR:-}"` prefixes every target path. Without `DESTDIR` they require root (exit 1). With `DESTDIR` they skip user creation, `chown`, `systemctl`, `runuser` and `sshd` checks. `umask 077`. Secrets and private directories get their mode from an explicit `chmod 0600` or `chmod 0700` call. Both scripts are idempotent.
  2. `install-client.sh <host> <controller_host> <controller_ip> <trigger_pubkey_file>`:
     - Validates the host name (exit 2) and that the pubkey file exists.
     - Installs `client/sbin/backup-run` to `$D/usr/local/sbin/backup-run` mode 0755.
     - Creates `$D/etc/backup` (0700) and `$D/var/lib/backup` (0700).
     - Creates `$D/etc/backup/client.conf` from the example with `@HOST@` and `@CONTROLLER@` replaced, only if absent, then `chmod 0600`.
     - Creates `$D/etc/backup/passphrase` from `head -c 32 /dev/urandom | base64 | tr -d '\n'`, only if absent, then `chmod 0600`.
     - Creates `$D/etc/backup/id_borg` with `ssh-keygen -q -t ed25519 -N '' -C "borg@<host>"`, only if absent, then `chmod 0600`.
     - Adds `from="<controller_ip>",restrict,command="/usr/local/sbin/backup-run" <pubkey>` to `$D/root/.ssh/authorized_keys` (dir 0700, file 0600) unless the key's base64 field already appears there.
     - Without `DESTDIR`: warns when `sshd -T` reports `permitrootlogin no`, and prints the needed `PermitRootLogin forced-commands-only` setting.
     - Prints next steps: copy `id_borg.pub` and `passphrase` to the controller and run `add-host`.
  3. `install-controller.sh install`:
     - Without `DESTDIR`: creates system user `borg` with home `/var/lib/borg` and shell `/bin/bash` if missing.
     - Installs `backup-ctl` 0755 to `$D/usr/local/sbin`, the six units 0644 to `$D/etc/systemd/system`.
     - Creates `$D/etc/backup-ctl` (0750), `passphrases` and `keys` under it (0700), `$D/srv/borg` (0700), `$D/var/lib/backup-ctl` (0700), `$D/var/lib/borg/.ssh` (0700).
     - Copies `controller.conf.example` to `controller.conf` if absent (`chmod 0640`). Creates an empty `hosts.conf` if absent (`chmod 0640`).
     - Creates `$D/etc/backup-ctl/id_trigger` with `ssh-keygen` if absent, then `chmod 0600`.
     - Without `DESTDIR`: `chown -R borg:borg` on those directories and files, `systemctl daemon-reload`, and `systemctl enable --now` the three timers.
     - Prints the trigger public key path for the client installs.
  4. `install-controller.sh add-host <name> <ssh_target> <client_ip> <client_borg_pubkey_file> <passphrase_file>`:
     - Validates the name (exit 2) and that both files exist.
     - Appends `<name> <ssh_target>` to `hosts.conf` unless a line starts with `<name> `.
     - Adds `from="<client_ip>",restrict,command="borg serve --append-only --restrict-to-repository /srv/borg/<name>" <pubkey>` to `$D/var/lib/borg/.ssh/authorized_keys` (0600) unless the key's base64 field already appears there.
     - Copies the passphrase to `$D/etc/backup-ctl/passphrases/<name>` (0600) if absent. If present with different content, exits 1 without changing anything.
     - If `$D/srv/borg/<name>` does not exist: runs `borg init --encryption=repokey-blake2 $D/srv/borg/<name>`, then `borg key export $D/srv/borg/<name> $D/etc/backup-ctl/keys/<name>.key` and `chmod 0600` on the key file. Both run with `BORG_PASSCOMMAND="cat <passphrase file on controller>"` and, without `DESTDIR`, as user `borg` via `runuser -u borg -- env BORG_PASSCOMMAND=... borg ...`.
     - Prints a reminder to store the key file and passphrase offline.
  5. `tests/test_install.sh` runs both scripts with `DESTDIR="$TEST_TMP/root"` and the real `ssh-keygen`, and checks: files exist at the listed paths; placeholders are replaced in `client.conf`; each `authorized_keys` line contains `restrict`, the `from=` address and the forced command; `chmod 0600` was logged for the passphrase, `id_borg`, `id_trigger` and the key export; a second run of each command leaves exactly one `authorized_keys` line and one `hosts.conf` line per host and does not change the passphrase; `add-host` with a different passphrase for an existing host exits 1; bad host names exit 2; `borg init` and `borg key export` appear in the stub log.
- Acceptance: `bash tests/run-tests.sh` exits 0 with `test_install.sh` reported PASS.

## S6. Cross-component test

- Model: Sonnet. Depends on: S2, S3.
- Files: `tests/test_integration.sh`.
- Work:
  1. Build a temporary client tree: `client.conf` with `BACKUP_PATHS` pointing at a temp data directory that contains the canary path, `LOCK_FILE` and `CANARY_FILE` under the temp directory.
  2. Build a temporary controller tree: `controller.conf`, `hosts.conf` with `web01 root@web01`, a passphrase file.
  3. Set `STUB_SSH_EXEC` to run the real `client/sbin/backup-run` with `BACKUP_CONF` pointing at the client config.
  4. Check: `backup-ctl run web01` exits 0; the `canary` state file holds the sha256 of the real canary file and its path; `last_archive` starts with `web01-`; the stub log shows `borg create` before `borg prune` and `borg compact`.
  5. Point `STUB_BORG_EXTRACT_FILE` at the canary file: `backup-ctl check web01` exits 0. Point it at a file with other content: exits 1.
  6. `backup-ctl status` prints `web01 OK`.
- Acceptance: `bash tests/run-tests.sh` exits 0 with `test_integration.sh` reported PASS.

## S7. Operator runbook

- Model: Haiku. Depends on: S5.
- Files: `README.md`.
- Work: Write the runbook from PLAN.md and the actual scripts. Sections: overview with the architecture diagram from PLAN.md; requirements; install order (controller `install`, client installs, controller `add-host`, sshd setting, first manual `backup-ctl run <host>`); restoring files (`borg list`, `borg extract` to a scratch directory on the controller, then copy back); key escrow; meaning of each alert and the response; the tamper guard procedure; manual end-to-end checklist for real machines; how to run the tests. Use only commands and paths that exist in the scripts.
- Acceptance: a Haiku helper confirms that every path and subcommand named in README.md exists in the scripts (report any that do not).

## S8. Docker lab (added after the first review)

- Model: Sonnet. Depends on: S1 to S7.
- Files: `lab/Dockerfile`, `lab/docker-compose.yml`, `lab/entrypoint.sh`, `lab/sshd-lab.conf`, `lab/run-e2e.sh`, `controller/install-controller.sh` (skip `systemctl` when systemd is not running), `tests/run-tests.sh` (lint `lab/` too).
- Acceptance: `bash tests/run-tests.sh` passes with `lab/` linted; `bash -n lab/run-e2e.sh`; advisor review of the diff. The lab itself cannot run here (no Docker).
- Status: done

## S9. Runbook update for the lab

- Model: Haiku. Depends on: S8.
- Files: `README.md`.
- Work: add a "Docker lab" section; correct the append-only checklist item so it expects the archive to vanish from `borg list` and the tamper guard to refuse the next prune.
- Status: done
