#!/usr/bin/env bash
# Cross-component test: backup-ctl triggers the real backup-run through the stub ssh.
set -u
# shellcheck source=lib/assert.sh
. "$(dirname "${BASH_SOURCE[0]}")/lib/assert.sh"

test_setup

DATA="$TEST_TMP/data"
CANARY="$DATA/canary/canary"
STATE="$TEST_TMP/state"
mkdir -p "$DATA" "$STATE" "$TEST_TMP/repos" "$TEST_TMP/pass"

# Client tree.
cat > "$TEST_TMP/client.conf" <<CONF
BACKUP_HOST="web01"
BORG_REPO="ssh://borg@controller/srv/borg/web01"
BORG_PASSCOMMAND="cat /etc/backup/passphrase"
BORG_RSH="ssh -o BatchMode=yes"
BACKUP_PATHS=("$DATA")
EXCLUDES=('*.tmp')
COMPRESSION="zstd,6"
PRE_HOOK=""
CANARY_FILE="$CANARY"
LOCK_FILE="$TEST_TMP/backup-run.lock"
CONF

# Controller tree.
printf 'web01 root@web01\n' > "$TEST_TMP/hosts.conf"
printf 'secret\n' > "$TEST_TMP/pass/web01"
cat > "$TEST_TMP/ctl.conf" <<CONF
REPO_BASE="$TEST_TMP/repos"
STATE_DIR="$STATE"
SSH_KEY="$TEST_TMP/id_trigger"
HOSTS_FILE="$TEST_TMP/hosts.conf"
PASSPHRASE_DIR="$TEST_TMP/pass"
MAX_AGE_HOURS=26
ALERT_CMD=""
CONF
printf 'web01-old\n' > "$TEST_TMP/list1"
export STUB_BORG_LIST_FILE="$TEST_TMP/list1"
export BACKUP_CTL_CONF="$TEST_TMP/ctl.conf"
export STUB_SSH_EXEC
STUB_SSH_EXEC="BACKUP_CONF=$(printf %q "$TEST_TMP/client.conf") bash $(printf %q "$REPO_ROOT/client/sbin/backup-run")"

CTL="$REPO_ROOT/controller/sbin/backup-ctl"
ctl() { bash "$CTL" "$@"; }

# run: the controller triggers the real client script.
ctl run web01 > "$TEST_TMP/out" 2> "$TEST_TMP/err"; rc=$?
assert_rc 0 "$rc" "run web01 exits 0"
assert_file_exists "$CANARY" "client wrote the canary file"
real_hash="$(sha256sum "$CANARY")"; real_hash="${real_hash%% *}"
assert_file_contains "$STATE/web01.canary" "$real_hash $CANARY" "canary state has real hash and path"
rec="$(cat "$STATE/web01.canary" 2>/dev/null)"
assert_eq "$CANARY" "${rec#* }" "controller canary path equals client CANARY_FILE"
archive="$(cat "$STATE/web01.last_archive" 2>/dev/null)"
case "$archive" in
  web01-*) ;;
  *) assert_eq "web01-*" "$archive" "last_archive starts with web01-" ;;
esac
ts="$(cat "$STATE/web01.last_success" 2>/dev/null)"
if [[ "$ts" =~ ^[0-9]+$ ]]; then assert_eq "ok" "ok" "last_success is a timestamp"; else assert_eq "digits" "$ts" "last_success is a timestamp"; fi
assert_file_contains "$STATE/web01.last_rc" "0" "last_rc is 0"

# Order of borg calls: create, prune, compact.
n_create="$(grep -n -F 'borg create' "$STUB_LOG" | head -n 1 | cut -d: -f1)"
n_prune="$(grep -n -F 'borg prune' "$STUB_LOG" | head -n 1 | cut -d: -f1)"
n_compact="$(grep -n -F 'borg compact' "$STUB_LOG" | head -n 1 | cut -d: -f1)"
if [ -n "$n_create" ] && [ -n "$n_prune" ] && [ -n "$n_compact" ] \
  && [ "$n_create" -lt "$n_prune" ] && [ "$n_prune" -lt "$n_compact" ]; then
  assert_eq "ok" "ok" "borg create before prune before compact"
else
  assert_eq "create<prune<compact" "create=$n_create prune=$n_prune compact=$n_compact" "borg call order"
fi

# check with a matching canary.
export STUB_BORG_EXTRACT_FILE="$CANARY"
ctl check web01 > /dev/null 2>&1; rc=$?
assert_rc 0 "$rc" "check with matching canary exits 0"

# check with different content.
printf 'tampered\n' > "$TEST_TMP/other"
export STUB_BORG_EXTRACT_FILE="$TEST_TMP/other"
ctl check web01 > /dev/null 2>&1; rc=$?
assert_rc 1 "$rc" "check with other content exits 1"

# status.
out="$(ctl status 2>/dev/null)"; rc=$?
assert_rc 0 "$rc" "status exits 0"
assert_contains "$out" "web01 OK" "status reports web01 OK"

test_finish
