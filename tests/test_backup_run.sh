#!/usr/bin/env bash
# Tests for client/sbin/backup-run.
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib/assert.sh"

test_setup

BR="$REPO_ROOT/client/sbin/backup-run"
DATA="$TEST_TMP/data"
CONF="$TEST_TMP/client.conf"
mkdir -p "$DATA"

# write_conf [key=value overrides as raw bash lines appended after the defaults]
write_conf() {
  cat > "$CONF" <<CONFEOF
BACKUP_HOST="web01"
BORG_REPO="ssh://borg@backup-ctl/srv/borg/web01"
BORG_PASSCOMMAND="cat $TEST_TMP/passphrase"
BORG_RSH="ssh -i $TEST_TMP/id_borg"
BACKUP_PATHS=("$DATA")
EXCLUDES=('/home/*/.cache' '*.tmp')
COMPRESSION="zstd,6"
PRE_HOOK=""
CANARY_FILE="$DATA/canary"
LOCK_FILE="$TEST_TMP/backup-run.lock"
CONFEOF
  printf '%s\n' "$@" >> "$CONF"
}

# run_br: runs backup-run, sets OUT, ERR and RC, and clears the stub log.
run_br() {
  : > "$STUB_LOG"
  rm -f "$STUB_LOG.env" "$DATA/canary"
  OUT="$(BACKUP_CONF="$CONF" bash "$BR" 2>"$TEST_TMP/err")"
  RC=$?
  ERR="$(cat "$TEST_TMP/err")"
}

# success
write_conf
run_br
assert_rc 0 "$RC" "success exits 0"
assert_eq 2 "$(printf '%s\n' "$OUT" | wc -l | tr -d ' ')" "success prints two stdout lines"
assert_contains "$OUT" "ARCHIVE web01-" "ARCHIVE line printed"
assert_contains "$OUT" "CANARY " "CANARY line printed"
assert_file_contains "$STUB_LOG" "borg create --stats --compression zstd,6 --exclude-caches" "borg create options logged"
assert_file_contains "$STUB_LOG" "--exclude /home/*/.cache --exclude *.tmp" "exclude args logged"
assert_file_contains "$STUB_LOG" "::web01-" "archive name logged"
assert_file_contains "$STUB_LOG.env" "BORG_REPO=ssh://borg@backup-ctl/srv/borg/web01" "BORG_REPO exported"
assert_file_contains "$STUB_LOG.env" "BORG_PASSCOMMAND=cat $TEST_TMP/passphrase" "BORG_PASSCOMMAND exported"

# canary hash
want="$(sha256sum "$DATA/canary")"
want="${want%% *}"
assert_contains "$OUT" "CANARY $want $DATA/canary" "CANARY hash matches sha256sum of canary file"
archive_line="$(printf '%s\n' "$OUT" | grep '^ARCHIVE ')"
assert_contains "$(cat "$STUB_LOG")" "::${archive_line#ARCHIVE }" "ARCHIVE line matches borg archive"
assert_file_contains "$DATA/canary" "backup canary host=web01 time=" "canary content"

# borg warning
STUB_BORG_RC=1
export STUB_BORG_RC
run_br
assert_rc 1 "$RC" "borg rc 1 exits 1"
assert_contains "$OUT" "ARCHIVE web01-" "warning still prints ARCHIVE"
assert_contains "$OUT" "CANARY " "warning still prints CANARY"

# borg error
STUB_BORG_RC=2
run_br
assert_rc 2 "$RC" "borg rc 2 exits 2"
assert_eq "" "$OUT" "borg error prints nothing on stdout"
unset STUB_BORG_RC

# pre-hook failure
write_conf 'PRE_HOOK="false"'
run_br
assert_rc 2 "$RC" "pre-hook failure exits 2"
assert_eq "" "$OUT" "pre-hook failure prints nothing on stdout"
assert_line_count "$STUB_LOG" "borg " 0 "borg not called after pre-hook failure"

# pre-hook success, output goes to stderr
write_conf 'PRE_HOOK="echo hook-ran"'
run_br
assert_rc 0 "$RC" "pre-hook success exits 0"
assert_not_contains "$OUT" "hook-ran" "pre-hook stdout does not reach stdout"
assert_contains "$ERR" "hook-ran" "pre-hook stdout goes to stderr"

# config permissions
for m in 664 606 666 020 002; do
  write_conf
  STUB_STAT_MODE="$m"
  run_br
  assert_rc 2 "$RC" "mode $m rejected"
  assert_line_count "$STUB_LOG" "borg " 0 "borg not called with mode $m"
done
for m in 600 644 640 400; do
  STUB_STAT_MODE="$m"
  run_br
  assert_rc 0 "$RC" "mode $m accepted"
done
STUB_STAT_MODE=600

# missing config
OUT="$(BACKUP_CONF="$TEST_TMP/nonexistent" bash "$BR" 2>/dev/null)"
assert_rc 2 "$?" "missing config exits 2"

# empty BACKUP_PATHS
write_conf 'BACKUP_PATHS=()'
run_br
assert_rc 2 "$RC" "empty BACKUP_PATHS rejected"

# canary outside paths, including a sibling with a shared prefix
write_conf "CANARY_FILE=\"$TEST_TMP/elsewhere/canary\""
run_br
assert_rc 2 "$RC" "canary outside paths rejected"
write_conf "CANARY_FILE=\"${DATA}2/canary\""
run_br
assert_rc 2 "$RC" "canary in prefix-sharing sibling rejected"
assert_line_count "$STUB_LOG" "borg " 0 "borg not called with bad canary"

# bad host names
for h in 'Web01' '../etc' '-web' 'web 01' ''; do
  write_conf "BACKUP_HOST=\"$h\""
  run_br
  assert_rc 2 "$RC" "host name '$h' rejected"
done

# SSH_ORIGINAL_COMMAND and arguments have no effect
write_conf
: > "$STUB_LOG"
SSH_ORIGINAL_COMMAND="rm -rf /" BACKUP_CONF="$CONF" bash "$BR" extra-arg --delete >/dev/null 2>&1
assert_rc 0 "$?" "SSH_ORIGINAL_COMMAND and arguments ignored"
assert_not_contains "$(cat "$STUB_LOG")" "rm -rf" "SSH_ORIGINAL_COMMAND not in borg command"
assert_not_contains "$(cat "$STUB_LOG")" "extra-arg" "arguments not in borg command"
assert_line_count "$STUB_LOG" "borg " 1 "borg called once"

# lock held
STUB_FLOCK_RC=1
export STUB_FLOCK_RC
run_br
assert_rc 2 "$RC" "lock held exits 2"
assert_eq "" "$OUT" "lock held prints nothing on stdout"
assert_line_count "$STUB_LOG" "borg " 0 "borg not called when lock held"
assert_file_contains "$STUB_LOG" "flock -n 9" "flock -n 9 called"
unset STUB_FLOCK_RC

test_finish
