#!/usr/bin/env bash
PASS=0
FAIL=0
TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
FX="$TESTS_DIR/fixtures"

assert_eq() {
  if [[ "$2" == "$1" ]]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL %s\n  expected: %q\n  actual:   %q\n' "$3" "$1" "$2"
  fi
}

assert_contains() {
  if [[ "$1" == *"$2"* ]]; then
    PASS=$((PASS + 1))
  else
    FAIL=$((FAIL + 1))
    printf 'FAIL %s\n  missing:  %q\n  in:       %q\n' "$3" "$2" "$1"
  fi
}

fresh_dirs() {
  export MON_STATE_DIR MON_LOG_DIR
  MON_STATE_DIR=$(mktemp -d)
  MON_LOG_DIR=$(mktemp -d)
}

finish() {
  echo "$(basename "$0"): pass=$PASS fail=$FAIL"
  [[ $FAIL -eq 0 ]]
}
