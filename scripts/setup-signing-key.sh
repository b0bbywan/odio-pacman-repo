#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause
#
# Put the signing key in the current GnuPG directory, which must not hold any
# other secret key, and print its fingerprint.

set -euo pipefail

die() { echo "error: $*" >&2; exit 1; }

usage() {
  cat <<EOF
Usage: setup-signing-key.sh --expect <fingerprint>
       setup-signing-key.sh --temporary

  --expect FPR   Import the key in GPG_PRIVATE_KEY. Fails unless it is the
                 only secret key and has this fingerprint.
  --temporary    Create a key valid for one day, for tests.

There is no fallback from one to the other: a publishing run without its
secret must fail, not sign with a temporary key.
EOF
}

# Print the fingerprint of each primary secret key.
fingerprints() {
  gpg --batch --with-colons --list-secret-keys \
    | awk -F: '$1 == "sec" { primary = 1 } $1 == "fpr" && primary { print $10; primary = 0 }'
}

import_key() {
  local expected="$1" found
  [ -n "${GPG_PRIVATE_KEY:-}" ] || die "GPG_PRIVATE_KEY is not set"
  printf '%s\n' "${GPG_PRIVATE_KEY}" | gpg --batch --quiet --import >&2

  found="$(fingerprints)"
  [ "${found}" = "${expected}" ] \
    || die "expected one secret key, ${expected}, found: ${found//$'\n'/, }"
  echo "${found}"
}

create_temporary_key() {
  local found
  found="$(fingerprints)"
  [ -z "${found}" ] || die "there is already a secret key: ${found//$'\n'/, }"
  gpg --batch --quiet --passphrase '' --quick-gen-key \
    "Odio Pacman Repository (temporary) <pacman@odio.love>" ed25519 sign 1d >&2
  fingerprints
}

case "${1:-}" in
  --expect)
    [ $# -eq 2 ] || { usage >&2; exit 2; }
    import_key "$2"
    ;;
  --temporary)
    [ $# -eq 1 ] || { usage >&2; exit 2; }
    create_temporary_key
    ;;
  -h|--help)
    usage
    ;;
  *)
    usage >&2
    exit 2
    ;;
esac
