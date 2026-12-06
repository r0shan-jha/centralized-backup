#!/usr/bin/env bash
# Runs the lint checks, then each tests/test_*.sh file in sorted order.
# Exits 1 when lint or any test file fails.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

# A file is a shell candidate when it starts with #! and either ends in .sh or sits in sbin/ or stubs/.
is_shell_candidate() {
  [ "$(head -c 2 "$1")" = "#!" ] || return 1
  case "$1" in
    *.sh | */sbin/* | */stubs/*) return 0 ;;
  esac
  return 1
}

lint_failed=0
lint_dirs=()
for dir in client controller tests lab; do
  if [ -d "$dir" ]; then
    lint_dirs+=("$dir")
  fi
done

while IFS= read -r file; do
  if [ -n "$(tr -cd '\r' < "$file")" ]; then
    printf '%s\n' "LINT FAIL: CR byte in $file"
    lint_failed=1
  fi
  if is_shell_candidate "$file" && ! bash -n "$file"; then
    printf '%s\n' "LINT FAIL: bash -n $file"
    lint_failed=1
  fi
done < <(find "${lint_dirs[@]}" -type f | sort)

if [ "$lint_failed" -eq 0 ]; then
  printf '%s\n' "LINT ok"
fi

passed=0
failed=0
for test_file in tests/test_*.sh; do
  [ -e "$test_file" ] || continue
  if bash "$test_file"; then
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
  fi
done

printf '%s passed, %s failed\n' "$passed" "$failed"

if [ "$lint_failed" -ne 0 ] || [ "$failed" -ne 0 ]; then
  exit 1
fi
exit 0
