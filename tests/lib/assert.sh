#!/usr/bin/env bash
# Assertion helpers and per-test setup. Sourced by tests/test_*.sh. Do not run this file directly.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TEST_FAILURES="${TEST_FAILURES:-0}"
TEST_TMP=""

# Creates TEST_TMP, puts tests/stubs first on PATH, and sets STUB_LOG and STUB_STAT_MODE.
# Unsets every other STUB_* variable before setting those two.
test_setup() {
  local name
  for name in $(compgen -v STUB_); do
    unset "$name"
  done
  TEST_TMP="$(mktemp -d)"
  export PATH="$REPO_ROOT/tests/stubs:$PATH"
  STUB_LOG="$TEST_TMP/stub.log"
  STUB_STAT_MODE=600
  export STUB_LOG STUB_STAT_MODE
  : > "$STUB_LOG"
}

# Records one failure and prints the message, the expected value and the actual value to stderr.
_fail() {
  TEST_FAILURES=$((TEST_FAILURES + 1))
  printf '%s\n' "FAIL: $1" >&2
  printf '%s\n' "  expected: $2" >&2
  printf '%s\n' "  actual:   $3" >&2
}

# assert_eq <expected> <actual> <msg>
assert_eq() {
  if [ "$1" = "$2" ]; then
    return 0
  fi
  _fail "$3" "$1" "$2"
  return 1
}

# assert_rc <expected> <actual> <msg>
assert_rc() {
  assert_eq "$1" "$2" "$3"
}

# assert_contains <haystack> <needle> <msg>
assert_contains() {
  case "$1" in
    *"$2"*) return 0 ;;
  esac
  _fail "$3" "text containing: $2" "$1"
  return 1
}

# assert_not_contains <haystack> <needle> <msg>
assert_not_contains() {
  case "$1" in
    *"$2"*)
      _fail "$3" "text not containing: $2" "$1"
      return 1
      ;;
  esac
  return 0
}

# assert_file_exists <path> <msg>
assert_file_exists() {
  if [ -f "$1" ]; then
    return 0
  fi
  _fail "$2" "file exists: $1" "missing"
  return 1
}

# assert_file_contains <path> <needle> <msg>
assert_file_contains() {
  if [ -f "$1" ] && grep -F -q -- "$2" "$1"; then
    return 0
  fi
  _fail "$3" "$1 contains: $2" "$(cat "$1" 2>/dev/null || echo '(no file)')"
  return 1
}

# assert_line_count <path> <needle> <count> <msg>
# Counts the lines of <path> that contain the fixed string <needle>.
assert_line_count() {
  local n=0
  if [ -f "$1" ]; then
    n="$(grep -F -c -- "$2" "$1" || true)"
  fi
  if [ "$n" = "$3" ]; then
    return 0
  fi
  _fail "$4" "$3 lines containing: $2" "$n"
  return 1
}

# Removes TEST_TMP, prints PASS or FAIL with this file name, and exits 0 or 1.
test_finish() {
  local name="${0##*/}"
  if [ -n "$TEST_TMP" ]; then
    rm -rf -- "$TEST_TMP"
  fi
  if [ "$TEST_FAILURES" -eq 0 ]; then
    printf '%s\n' "PASS $name"
    exit 0
  fi
  printf '%s\n' "FAIL $name ($TEST_FAILURES failures)"
  exit 1
}
