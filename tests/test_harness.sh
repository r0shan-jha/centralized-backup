#!/usr/bin/env bash
# Checks the stubs in tests/stubs/ and the helpers in tests/lib/assert.sh.
set -u

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
. "$HERE/lib/assert.sh"

test_setup

# Runs one assert helper with its output hidden, then checks that it recorded exactly one failure.
expect_fail() {
  local before="$TEST_FAILURES"
  "$@" >/dev/null 2>&1
  assert_eq "$((before + 1))" "$TEST_FAILURES" "failing helper records one failure: $1"
  TEST_FAILURES="$before"
}

# borg stub
borg create --stats ::arch /etc >/dev/null
assert_file_contains "$STUB_LOG" "borg create --stats ::arch /etc" "borg stub logs its arguments"

BORG_REPO=ssh://r BORG_PASSCOMMAND='cat /p' BORG_RSH='ssh -i k' borg list ssh://r >/dev/null
assert_file_contains "$STUB_LOG.env" "BORG_REPO=ssh://r BORG_PASSCOMMAND=cat /p BORG_RSH=ssh -i k" "borg stub logs the borg environment"

borg --verbose list --short r >/dev/null
assert_file_contains "$STUB_LOG" "borg --verbose list --short r" "borg stub logs options before the subcommand"

STUB_BORG_RC=1 borg create x >/dev/null
assert_rc 1 "$?" "borg stub exits with STUB_BORG_RC"

STUB_BORG_RC=1 STUB_BORG_RC_create=2 borg create x >/dev/null
assert_rc 2 "$?" "STUB_BORG_RC_<sub> overrides STUB_BORG_RC"

STUB_BORG_RC=1 STUB_BORG_RC_create=2 borg list x >/dev/null
assert_rc 1 "$?" "STUB_BORG_RC applies when no subcommand code is set"

STUB_BORG_RC_list=3 borg --verbose list x >/dev/null
assert_rc 3 "$?" "subcommand code is found after options"

borg info x >/dev/null
assert_rc 0 "$?" "borg stub exits 0 by default"

printf '%s\n' "arch-1" "arch-2" > "$TEST_TMP/list.txt"
out="$(STUB_BORG_LIST_FILE="$TEST_TMP/list.txt" borg list --short r)"
assert_contains "$out" "arch-2" "borg list prints STUB_BORG_LIST_FILE"

printf '%s\n' "canary-data" > "$TEST_TMP/extracted.txt"
out="$(STUB_BORG_EXTRACT_FILE="$TEST_TMP/extracted.txt" borg extract --stdout r::a etc/canary)"
assert_eq "canary-data" "$out" "borg extract prints STUB_BORG_EXTRACT_FILE"

borg init --encryption=repokey-blake2 "$TEST_TMP/repo/new" >/dev/null
if [ -d "$TEST_TMP/repo/new" ]; then created=yes; else created=no; fi
assert_eq yes "$created" "borg init creates its last argument as a directory"

borg key export "$TEST_TMP/repo/new" "$TEST_TMP/key.file" >/dev/null
assert_file_contains "$TEST_TMP/key.file" "stub-key" "borg key export writes the stub key"

# ssh stub
ssh -i k host 'echo hi' >/dev/null
assert_file_contains "$STUB_LOG" "ssh -i k host echo hi" "ssh stub logs its arguments"

out="$(STUB_SSH_OUTPUT="ARCHIVE x" ssh host)"
assert_eq "ARCHIVE x" "$out" "ssh stub prints STUB_SSH_OUTPUT"

STUB_SSH_RC=5 ssh host >/dev/null
assert_rc 5 "$?" "ssh stub exits with STUB_SSH_RC"

ssh host >/dev/null
assert_rc 0 "$?" "ssh stub exits 0 by default"

out="$(STUB_SSH_EXEC='echo from-exec; exit 4' ssh host)"
rc=$?
assert_rc 4 "$rc" "ssh stub returns the exit code of STUB_SSH_EXEC"
assert_eq "from-exec" "$out" "ssh stub runs STUB_SSH_EXEC"

# flock stub
flock -n 9 >/dev/null
assert_rc 0 "$?" "flock stub exits 0 by default"

STUB_FLOCK_RC=1 flock -n 9 >/dev/null
assert_rc 1 "$?" "flock stub exits with STUB_FLOCK_RC"

assert_file_contains "$STUB_LOG" "flock -n 9" "flock stub logs its arguments"

# stat stub
printf '%s' "abc" > "$TEST_TMP/sized.txt"
out="$(stat -c %a "$TEST_TMP/sized.txt")"
assert_eq "600" "$out" "stat stub prints STUB_STAT_MODE for stat -c %a"

out="$(STUB_STAT_MODE=664 stat -c %a "$TEST_TMP/sized.txt")"
assert_eq "664" "$out" "stat stub prints a changed STUB_STAT_MODE"

out="$(STUB_STAT_MODE=664 stat -c %s "$TEST_TMP/sized.txt")"
assert_eq "3" "$out" "stat stub runs the real stat for other arguments"

assert_file_contains "$STUB_LOG" "stat -c %a $TEST_TMP/sized.txt" "stat stub logs its arguments"

# chmod stub
chmod 0600 "$TEST_TMP/missing" 2>/dev/null
assert_rc 0 "$?" "chmod stub ignores the exit code of the real chmod"

assert_file_contains "$STUB_LOG" "chmod 0600 $TEST_TMP/missing" "chmod stub logs its arguments"

# assert helpers
assert_eq "same" "same" "assert_eq passes on equal values"
expect_fail assert_eq "a" "b" "assert_eq fails on different values"
out="$(assert_eq "a" "b" "the message" 2>&1)"
assert_contains "$out" "FAIL: the message" "assert_eq prints the failure message"
assert_contains "$out" "expected: a" "assert_eq prints the expected value"
assert_contains "$out" "actual:   b" "assert_eq prints the actual value"

assert_rc 0 0 "assert_rc passes on equal codes"
expect_fail assert_rc 0 1 "assert_rc fails on different codes"

assert_contains "hello world" "lo wo" "assert_contains passes when the text is present"
expect_fail assert_contains "abc" "xyz" "assert_contains fails when the text is absent"

assert_not_contains "abc" "xyz" "assert_not_contains passes when the text is absent"
expect_fail assert_not_contains "abc" "b" "assert_not_contains fails when the text is present"

assert_file_exists "$STUB_LOG" "assert_file_exists passes for an existing file"
expect_fail assert_file_exists "$TEST_TMP/missing" "assert_file_exists fails for a missing file"

printf '%s\n' "a1" "a2" "b" > "$TEST_TMP/lines.txt"
assert_file_contains "$TEST_TMP/lines.txt" "b" "assert_file_contains passes when the file has the text"
expect_fail assert_file_contains "$TEST_TMP/lines.txt" "zzz" "assert_file_contains fails when the text is absent"
expect_fail assert_file_contains "$TEST_TMP/missing" "b" "assert_file_contains fails for a missing file"

assert_line_count "$TEST_TMP/lines.txt" "a" 2 "assert_line_count passes on the right count"
assert_line_count "$TEST_TMP/lines.txt" "zzz" 0 "assert_line_count counts zero matches"
expect_fail assert_line_count "$TEST_TMP/lines.txt" "a" 1 "assert_line_count fails on a wrong count"
expect_fail assert_line_count "$TEST_TMP/missing" "a" 1 "assert_line_count fails for a missing file"

# test_finish, run in subshells because it exits
d="$(mktemp -d)"
out="$( (TEST_TMP="$d"; TEST_FAILURES=0; test_finish) 2>&1 )"
rc=$?
assert_eq "PASS test_harness.sh" "$out" "test_finish prints PASS when there are no failures"
assert_rc 0 "$rc" "test_finish exits 0 when there are no failures"
if [ -d "$d" ]; then removed=no; else removed=yes; fi
assert_eq "yes" "$removed" "test_finish removes TEST_TMP"

d="$(mktemp -d)"
out="$( (TEST_TMP="$d"; TEST_FAILURES=2; test_finish) 2>&1 )"
rc=$?
assert_eq "FAIL test_harness.sh (2 failures)" "$out" "test_finish prints FAIL with the failure count"
assert_rc 1 "$rc" "test_finish exits 1 when there are failures"

test_finish
