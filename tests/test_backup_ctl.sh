#!/usr/bin/env bash
# Tests for controller/sbin/backup-ctl, using the stub borg, ssh, flock and stat.
set -u
# shellcheck source=lib/assert.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/assert.sh"

CTL="$REPO_ROOT/controller/sbin/backup-ctl"
HASH_A="$(printf 'a%.0s' $(seq 1 64))"
HASH_B="$(printf 'b%.0s' $(seq 1 64))"

# Fresh environment with config, hosts file, alert script and a list file of 3 archives.
new_env() {
  [ -z "$TEST_TMP" ] || rm -rf -- "$TEST_TMP"
  test_setup
  mkdir -p "$TEST_TMP/state" "$TEST_TMP/repos" "$TEST_TMP/pass"
  printf 'web01 root@web01\ndb01 root@db01\n' > "$TEST_TMP/hosts.conf"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "$1" >> "%s/alerts"\n' "$TEST_TMP" > "$TEST_TMP/alert.sh"
  /usr/bin/chmod 755 "$TEST_TMP/alert.sh"
  cat > "$TEST_TMP/ctl.conf" <<CONF
REPO_BASE="$TEST_TMP/repos"
STATE_DIR="$TEST_TMP/state"
SSH_KEY="$TEST_TMP/id_trigger"
HOSTS_FILE="$TEST_TMP/hosts.conf"
PASSPHRASE_DIR="$TEST_TMP/pass"
MAX_AGE_HOURS=26
ALERT_CMD="$TEST_TMP/alert.sh"
CONF
  printf 'web01-1\nweb01-2\nweb01-3\n' > "$TEST_TMP/list3"
  export STUB_BORG_LIST_FILE="$TEST_TMP/list3"
  export BACKUP_CTL_CONF="$TEST_TMP/ctl.conf"
}

ctl() {
  bash "$CTL" "$@"
}

ssh_ok_output() {
  printf 'ARCHIVE %s-2026-01-01T010000Z\nCANARY %s /var/lib/backup/canary' "$1" "$2"
}

new_env
export STUB_SSH_OUTPUT
STUB_SSH_OUTPUT="$(ssh_ok_output web01 "$HASH_A")"
ctl run web01 > "$TEST_TMP/out" 2> "$TEST_TMP/err"; rc=$?
assert_rc 0 "$rc" "run success exits 0"
assert_file_exists "$TEST_TMP/state/web01.last_success" "last_success written"
assert_file_contains "$TEST_TMP/state/web01.last_archive" "web01-2026-01-01T010000Z" "last_archive written"
assert_file_contains "$TEST_TMP/state/web01.canary" "$HASH_A /var/lib/backup/canary" "canary written"
assert_file_contains "$TEST_TMP/state/web01.last_rc" "0" "last_rc 0"
assert_eq "$(cat "$TEST_TMP/list3")" "$(cat "$TEST_TMP/state/web01.archives" 2>/dev/null)" "archives file written by run"
assert_file_contains "$STUB_LOG" "borg prune --glob-archives web01-* --keep-daily 7 --keep-weekly 4 --keep-monthly 6" "prune called"
assert_file_contains "$STUB_LOG" "borg compact" "compact called"
assert_file_contains "$STUB_LOG" "ssh -i $TEST_TMP/id_trigger -o BatchMode=yes" "ssh options"
assert_file_contains "$STUB_LOG" "root@web01" "ssh target"
assert_file_contains "$STUB_LOG.env" "BORG_PASSCOMMAND=cat $TEST_TMP/pass/web01" "passcommand for host"
assert_eq "" "$(cat "$TEST_TMP/alerts" 2>/dev/null)" "no alert on success"

# run with ssh rc 1 is a warning: state written, exit 0
new_env
export STUB_SSH_OUTPUT STUB_SSH_RC=1
STUB_SSH_OUTPUT="$(ssh_ok_output web01 "$HASH_A")"
err="$(ctl run web01 2>&1 >/dev/null)"; rc=$?
assert_rc 0 "$rc" "run with warning exits 0"
assert_contains "$err" "warning" "warning logged"
assert_file_contains "$TEST_TMP/state/web01.last_rc" "1" "last_rc 1"
assert_file_exists "$TEST_TMP/state/web01.last_success" "last_success written on warning"

# run with ssh rc 2
new_env
export STUB_SSH_RC=2
ctl run web01 >/dev/null 2>&1; rc=$?
assert_rc 1 "$rc" "run with ssh rc 2 exits 1"
assert_file_contains "$TEST_TMP/alerts" "backup-ctl: backup of web01 failed with exit code 2" "alert called"
assert_file_contains "$TEST_TMP/state/web01.last_rc" "2" "last_rc 2"
assert_eq "no" "$([ -e "$TEST_TMP/state/web01.last_success" ] && echo yes || echo no)" "no last_success on failure"

# missing CANARY line
new_env
export STUB_SSH_OUTPUT="ARCHIVE web01-x"
ctl run web01 >/dev/null 2>&1; rc=$?
assert_rc 1 "$rc" "missing CANARY exits 1"
assert_file_contains "$TEST_TMP/alerts" "protocol error" "protocol error alerted"
assert_eq "no" "$([ -e "$TEST_TMP/state/web01.last_success" ] && echo yes || echo no)" "no state on protocol error"

# strict protocol: wrong host prefix, bad hash, relative path, extra line
for bad in \
  "$(printf 'ARCHIVE db01-x\nCANARY %s /c' "$HASH_A")" \
  "$(printf 'ARCHIVE web01-x\nCANARY %s /c' "ABC")" \
  "$(printf 'ARCHIVE web01-x\nCANARY %s c' "$HASH_A")" \
  "$(printf 'ARCHIVE web01-x\nCANARY %s /c\nHELLO' "$HASH_A")"; do
  new_env
  export STUB_SSH_OUTPUT="$bad"
  ctl run web01 >/dev/null 2>&1; rc=$?
  assert_rc 1 "$rc" "strict protocol rejects: $bad"
  assert_file_contains "$TEST_TMP/alerts" "protocol error" "protocol error alerted: $bad"
done

# run-all continues past a failed first host
new_env
export STUB_SSH_EXEC='if [ ! -e "'"$TEST_TMP"'/seen" ]; then : > "'"$TEST_TMP"'/seen"; exit 2; fi; echo "ARCHIVE db01-x"; echo "CANARY '"$HASH_A"' /c/f"'
ctl run-all >/dev/null 2>&1; rc=$?
assert_rc 1 "$rc" "run-all exits 1 when one host fails"
assert_file_exists "$TEST_TMP/state/db01.last_success" "second host still ran"
assert_file_contains "$TEST_TMP/state/web01.last_rc" "2" "first host rc recorded"
assert_line_count "$STUB_LOG" "flock -w 3600 9" 1 "run-all locks once"

# prune refuses when a recorded archive is missing, even though the count grew back
new_env
printf 'web01-a\nweb01-b\n' > "$TEST_TMP/state/web01.archives"
printf 'web01-b\nweb01-c\n' > "$TEST_TMP/list_swap"
export STUB_BORG_LIST_FILE="$TEST_TMP/list_swap"
ctl prune web01 >/dev/null 2>&1; rc=$?
assert_rc 1 "$rc" "prune refuses when a recorded archive is missing"
assert_file_contains "$TEST_TMP/alerts" "archives missing on web01 since last prune: web01-a; inspect the repository transaction log before pruning" "missing archive alerted"
assert_line_count "$STUB_LOG" "borg prune" 0 "borg prune not called"
assert_eq "web01-a web01-b" "$(tr '\n' ' ' < "$TEST_TMP/state/web01.archives" | sed 's/ $//')" "archives file not overwritten on refusal"

# prune runs when the current list is a superset, and rewrites the archives file
new_env
printf 'web01-1\nweb01-2\n' > "$TEST_TMP/state/web01.archives"
ctl prune web01 >/dev/null 2>&1; rc=$?
assert_rc 0 "$rc" "prune ok with a superset list"
assert_line_count "$STUB_LOG" "borg prune" 1 "borg prune called"
assert_eq "$(cat "$TEST_TMP/list3")" "$(cat "$TEST_TMP/state/web01.archives" 2>/dev/null)" "archives file rewritten from the list"

# prune without a recorded file runs and writes it
new_env
ctl prune web01 >/dev/null 2>&1; rc=$?
assert_rc 0 "$rc" "prune ok without a recorded file"
assert_eq "$(cat "$TEST_TMP/list3")" "$(cat "$TEST_TMP/state/web01.archives" 2>/dev/null)" "archives file written by prune"

# state write failure: a directory blocks last_success.tmp
new_env
export STUB_SSH_OUTPUT
STUB_SSH_OUTPUT="$(ssh_ok_output web01 "$HASH_A")"
mkdir "$TEST_TMP/state/web01.last_success.tmp"
ctl run web01 >/dev/null 2>&1; rc=$?
assert_rc 1 "$rc" "run exits 1 when a state file cannot be written"
assert_file_contains "$TEST_TMP/alerts" "cannot write state file $TEST_TMP/state/web01.last_success" "state write failure alerted"

# lock timeout alerts
new_env
export STUB_FLOCK_RC=1
ctl prune web01 >/dev/null 2>&1; rc=$?
assert_rc 1 "$rc" "lock timeout exits 1"
assert_file_contains "$TEST_TMP/alerts" "lock" "lock timeout alerted"

# prune failure
new_env
export STUB_BORG_RC_prune=2
ctl prune web01 >/dev/null 2>&1; rc=$?
assert_rc 1 "$rc" "prune failure exits 1"
assert_file_contains "$TEST_TMP/alerts" "borg prune failed" "prune failure alerted"

# compact failure after a successful prune still records the post-prune archives
new_env
export STUB_BORG_RC_compact=2
ctl prune web01 >/dev/null 2>&1; rc=$?
assert_rc 1 "$rc" "compact failure exits 1"
assert_file_contains "$STUB_LOG" "borg prune" "prune called before compact failure"
assert_eq "$(cat "$TEST_TMP/list3")" "$(cat "$TEST_TMP/state/web01.archives" 2>/dev/null)" "archives file written before compact"

# check with matching and different canary
new_env
printf '1700000000\n' > "$TEST_TMP/state/web01.last_success"
printf 'web01-x\n' > "$TEST_TMP/state/web01.last_archive"
printf 'canary content\n' > "$TEST_TMP/canary_file"
sum="$(sha256sum "$TEST_TMP/canary_file")"; sum="${sum%% *}"
printf '%s /var/lib/backup/canary\n' "$sum" > "$TEST_TMP/state/web01.canary"
export STUB_BORG_EXTRACT_FILE="$TEST_TMP/canary_file"
ctl check web01 >/dev/null 2>&1; rc=$?
assert_rc 0 "$rc" "check passes with matching canary"
assert_file_contains "$STUB_LOG" "borg check $TEST_TMP/repos/web01" "borg check called"
assert_file_contains "$STUB_LOG" "borg extract --stdout $TEST_TMP/repos/web01::web01-x var/lib/backup/canary" "extract args"
printf 'other\n' > "$TEST_TMP/other_file"
export STUB_BORG_EXTRACT_FILE="$TEST_TMP/other_file"
ctl check web01 >/dev/null 2>&1; rc=$?
assert_rc 1 "$rc" "check fails with different canary"
assert_file_contains "$TEST_TMP/alerts" "canary mismatch" "mismatch alerted"

# check with no state
new_env
ctl check web01 >/dev/null 2>&1; rc=$?
assert_rc 1 "$rc" "check without state fails"
assert_file_contains "$TEST_TMP/alerts" "web01" "no-state alerted"

# check-all continues past a failure
new_env
printf 'db01-x\n' > "$TEST_TMP/state/db01.last_archive"
printf '%s /c\n' "$HASH_A" > "$TEST_TMP/state/db01.canary"
ctl check-all >/dev/null 2>&1; rc=$?
assert_rc 1 "$rc" "check-all exits 1"
assert_line_count "$STUB_LOG" "borg check" 2 "check-all checked both hosts"

# status
new_env
now="$(date +%s)"
printf '%s\n' "$((now - 3600))" > "$TEST_TMP/state/web01.last_success"
printf 'web01-x\n' > "$TEST_TMP/state/web01.last_archive"
ctl status > "$TEST_TMP/out" 2>/dev/null; rc=$?
out="$(cat "$TEST_TMP/out")"
assert_rc 1 "$rc" "status exits 1 when a host is NEVER"
assert_contains "$out" "web01 OK age=1h archive=web01-x" "status OK line"
assert_contains "$out" "db01 NEVER" "status NEVER line"
printf '%s\n' "$((now - 30 * 3600))" > "$TEST_TMP/state/web01.last_success"
printf '%s\n' "$now" > "$TEST_TMP/state/db01.last_success"
ctl status > "$TEST_TMP/out" 2>/dev/null; rc=$?
out="$(cat "$TEST_TMP/out")"
assert_rc 1 "$rc" "status exits 1 when stale"
assert_contains "$out" "web01 STALE age=30h archive=web01-x" "status STALE line"
printf '%s\n' "$now" > "$TEST_TMP/state/web01.last_success"
ctl status >/dev/null 2>&1; rc=$?
assert_rc 0 "$rc" "status exits 0 when all OK"

# host name and config checks
new_env
ctl run ../etc >/dev/null 2>&1; rc=$?
assert_rc 2 "$rc" "bad host name exits 2"
ctl run Web01 >/dev/null 2>&1; rc=$?
assert_rc 2 "$rc" "uppercase host name exits 2"
ctl run nosuchhost >/dev/null 2>&1; rc=$?
assert_rc 2 "$rc" "unknown host exits 2"
ctl >/dev/null 2>&1; rc=$?
assert_rc 2 "$rc" "no subcommand exits 2"
ctl bogus >/dev/null 2>&1; rc=$?
assert_rc 2 "$rc" "unknown subcommand exits 2"
export STUB_STAT_MODE=666
ctl status >/dev/null 2>&1; rc=$?
assert_rc 1 "$rc" "config mode 666 rejected"
export STUB_STAT_MODE=620
ctl status >/dev/null 2>&1; rc=$?
assert_rc 1 "$rc" "config mode 620 rejected"
export STUB_STAT_MODE=602
ctl status >/dev/null 2>&1; rc=$?
assert_rc 1 "$rc" "config mode 602 rejected"
export STUB_STAT_MODE=640
ctl status >/dev/null 2>&1; rc=$?
assert_rc 1 "$rc" "mode 640 accepted (status exits 1 because hosts are NEVER, not 1 from config)"
assert_eq "no" "$(ctl status 2>&1 | grep -c 'writable' | grep -qv '^0$' && echo yes || echo no)" "mode 640 not reported as writable"
BACKUP_CTL_CONF="$TEST_TMP/missing.conf" ctl status >/dev/null 2>&1; rc=$?
assert_rc 1 "$rc" "missing config exits 1"

test_finish
