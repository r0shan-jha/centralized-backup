# Review

Reviewer: advisor (Opus). Scope: every file under `client/`, `controller/` and `tests/`, plus README.md, checked against PLAN.md.

## Issues

| Id | Severity | Location | Problem | Fix | Status |
|---|---|---|---|---|---|
| R1 | High | `controller/sbin/backup-ctl` `prune_host` | The tamper guard compares archive counts only. A compromised client can delete one old archive in append-only mode, the night's new archive restores the count, the guard passes, and the controller's prune commits the delete. This defeats PLAN.md risk 2. | After each prune, write the sorted archive names to `$STATE_DIR/<host>.archives`. Before pruning, refuse and alert when any recorded name is missing from `borg list --short`. Remove `archive_count`. | fixed, verified |
| R2 | Medium | `controller/sbin/backup-ctl` `run_host`, `write_state` | Functions run under `\|\|`, so `set -e` is off inside them. A failed state write, for example on a full disk, is ignored and `run` still reports success. | `write_state` alerts and returns 1 when the write or `mv` fails. Every caller returns 1 on that failure. | fixed, verified |
| R3 | Medium | `controller/sbin/backup-ctl` `take_lock` | When the lock wait times out, the script exits 1 without calling `alert`. A weekly `check-all` blocked by a long `run-all` is skipped silently, and `status` does not detect a missed check. | Call `alert "could not get the lock ..."` before exiting. | fixed, verified |
| R4 | Low | `client/install-client.sh`, `controller/install-controller.sh` | When an existing `authorized_keys` does not end in a newline, the new line is joined onto the last key and both keys break. | Before appending, add a newline when the file is non-empty and its last byte is not a newline. | fixed, verified |
| R5 | Low | `tests/test_integration.sh` | `assert_file_contains ... ""` for `last_success` only proves the file exists. | Assert that the content matches `^[0-9]+$`. | fixed, verified |
| R6 | Low | `controller/systemd/backup-ctl-check.timer`, `backup-ctl-status.timer` | `RandomizedDelaySec=600` is present, and STEPS.md asked for it on the run timer only. | Accepted: a delay of up to 10 minutes on the weekly check and the hourly status does no harm. STEPS.md updated to match. | closed |
| R7 | Medium | `controller/sbin/backup-ctl` `prune_host` | The archives file is rewritten only after `borg compact`. If prune succeeds and compact fails, the file still lists the archives prune removed, and every later run refuses to prune with a false tamper alert. | Rewrite the archives file right after `borg prune` succeeds, before `borg compact`. Add a test with `STUB_BORG_RC_compact=2`: the run fails, and the archives file equals the post-prune list. | fixed, verified |
| R8 | Low | `controller/etc/backup-ctl/controller.conf.example` line 5 | The `STATE_DIR` comment still says "archive count" after R1 replaced it with the archive name list. | Change "archive count" to "archive list". | fixed, verified |
| R9 | Low | project root | A git checkout on Windows with `core.autocrlf=true` would give the scripts CRLF line endings, and they would fail inside the Linux lab containers. | Add `.gitattributes` with `* text=auto eol=lf`. | fixed, verified |
| R10 | Medium | `README.md` manual checklist, append-only test | The expected result says the deleted archive stays in `borg list`. In borg append-only mode the delete is recorded and the archive most likely disappears from the list. The protection is the tamper guard plus the transaction log. | Change the expected result: the archive may vanish from `borg list`; `backup-ctl prune` must refuse with `archives missing`; recovery uses the transaction log. Mark it unverified until the lab runs. | fixed, verified (expected borg behavior still unconfirmed until the lab runs) |

## Checked with no issue found

- Secrets: no private key, passphrase or token in the repository. Install scripts generate them on the target.
- Forced commands: the client trigger key runs only `backup-run`, which ignores `SSH_ORIGINAL_COMMAND`. The controller key runs only `borg serve --append-only --restrict-to-repository /srv/borg/<host>`. Both have `restrict` and `from=`.
- Input validation: host names checked before any path use in all four scripts. Install scripts validate IPs, controller host and ssh target before writing them into `authorized_keys` or sed.
- Config loading: both runtime scripts refuse a config writable by group or others before sourcing it.
- Exit codes: borg and ssh exit codes are captured without `set -e` aborting, and `run-all`/`check-all` continue past a failed host.

## Not verified

- No run on real Linux with real borg, ssh, flock, systemd or sshd. This machine has no Docker, WSL or Linux host. The Docker lab in `lab/` covers this once the user runs it; it has only had a syntax check here.
- The no-`DESTDIR` branches of both installers (`useradd`, `chown`, `runuser`, `systemctl`, `sshd -T`) never ran.
- shellcheck is not installed. Lint is `bash -n` only.
