# shellcheck shell=bash
# SPDX-License-Identifier: BSD-2-Clause
#
# Test helpers. Each test runs in a subshell with its own directory, $T.

# Used by the test files.
# shellcheck disable=SC2034
ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

fail() { echo "    $*" >&2; exit 1; }

assert_eq() {
  [ "$1" = "$2" ] || fail "expected: $1" $'\n   '"     got: $2"
}

assert_contains() {
  [[ "$1" == *"$2"* ]] || fail "expected to find: $2" $'\n   '"             in: $1"
}

# Run a command and set STATUS, OUT (stdout) and ERR (stderr).
# shellcheck disable=SC2034
run() {
  STATUS=0
  "$@" > "${T}/stdout" 2> "${T}/stderr" || STATUS=$?
  OUT="$(cat "${T}/stdout")"
  ERR="$(cat "${T}/stderr")"
}

assert_fails() {
  [ "${STATUS}" -ne 0 ] || fail "expected a failure, got exit 0"
}

assert_succeeds() {
  [ "${STATUS}" -eq 0 ] || fail "expected exit 0, got ${STATUS}: ${ERR}"
}

# Run the named tests, then exit 1 if any of them failed.
run_tests() {
  local name status failed=0
  for name in "$@"; do
    T="$(mktemp -d)"
    # Not part of a && or || list: that would turn off set -e in the test.
    set +e
    (
      set -e
      "${name}"
    )
    status=$?
    set -e
    rm -rf "${T}"
    if [ "${status}" -eq 0 ]; then
      echo "ok   ${name}"
    else
      echo "FAIL ${name}"
      failed=$((failed + 1))
    fi
  done
  echo "$(($# - failed))/$# passed"
  [ "${failed}" -eq 0 ]
}
