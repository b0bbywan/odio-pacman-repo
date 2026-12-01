#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause
#
# Install every package of an assembled repository, one at a time, and check
# that it can start. Runs package code: only use it in a disposable container
# without secrets.

set -euo pipefail

EXPECTED_PACKAGES=9

die() { echo "error: $*" >&2; exit 1; }

usage() {
  cat <<EOF
Usage: smoke-test.sh <site-dir> <kiosk-smoke-test>

Uses <site-dir> as a client would, then installs, checks and removes each of
its packages. Prints "ok <package>" or "FAIL <package>: <reason>" for each
one, and exits 1 if any failed. Run it as root in a disposable Arch container.

  <site-dir>           Output of 'build-pacman-repo.sh build'
  <kiosk-smoke-test>   packaging/arch/smoke-test.sh from odio-framebuffer-ui

Environment:
  PACMAN_ARGS   Extra options for pacman installs, separated by spaces
EOF
}

# Why the current package failed, if it did.
REASONS=()
LOG="$(mktemp)"

show_log() {
  echo "--- $1"
  tail -n 30 "${LOG}"
  echo "---"
} >&2

install_packages() {
  pacman -S --noconfirm "${PACMAN_OPTIONS[@]}" "$@" > "${LOG}" 2>&1
}

configure_pacman() {
  local site="$1" fingerprint
  fingerprint="$(gpg --batch --with-colons --show-keys "${site}/key.gpg" \
    | awk -F: '$1 == "fpr" { print $10; exit }')"
  [ -n "${fingerprint}" ] || die "no key in ${site}/key.gpg"

  pacman-key --init
  pacman-key --populate
  pacman-key --add "${site}/key.gpg"
  pacman-key --lsign-key "${fingerprint}"

  # Same settings as in README.md, but for the server.
  cat >> /etc/pacman.conf <<EOF

[odio]
SigLevel = Required DatabaseOptional
Server = file://${site}/\$arch
EOF
  pacman -Syu --noconfirm "${PACMAN_OPTIONS[@]}"
}

# Print bytes of a file in hexadecimal.
#   $1 file   $2 offset   $3 count
read_bytes() {
  od -An -tx1 -j "$2" -N "$3" -- "$1" | tr -d ' \n'
}

# Every binary must be for this architecture, with all its libraries and
# symbols.
check_libraries() {
  local path machine output problems status
  case "$(uname -m)" in
    x86_64)  machine=3e00 ;;
    aarch64) machine=b700 ;;
    *) die "unsupported architecture: $(uname -m)" ;;
  esac
  while IFS= read -r path; do
    if [ ! -f "${path}" ] || [ -L "${path}" ]; then
      continue
    fi
    [ "$(read_bytes "${path}" 0 4)" = 7f454c46 ] || continue

    # e_machine. ldd has the same message for a static binary and for another
    # architecture.
    if [ "$(read_bytes "${path}" 18 2)" != "${machine}" ]; then
      REASONS+=("${path}: built for another architecture")
      continue
    fi

    status=0
    output="$(ldd -r "${path}" 2>&1)" || status=$?
    if problems="$(grep -E 'not found|undefined symbol' <<< "${output}")"; then
      REASONS+=("${path}: $(tr -s '[:space:]' ' ' <<< "${problems}")")
    elif [ "${status}" -ne 0 ] && [[ "${output}" != *"not a dynamic executable"* ]]; then
      REASONS+=("${path}: $(tr -s '[:space:]' ' ' <<< "${output}")")
    fi
  done < <(pacman -Qlq "$1")
}

# The modules that the services use: the top-level ones import almost nothing.
check_modules() {
  local module error
  local -a modules=()
  case "$1" in
    python-snapcast) modules=(snapcast.control) ;;
    snapclientmpris) modules=(snapclientmpris.cli snapclientmpris.snapclientmpris snapclientmpris.mpris) ;;
    mpd2mpris)       modules=(mpd2mpris.cli) ;;
  esac
  for module in "${modules[@]}"; do
    error="$(python -I -c "import ${module}" 2>&1)" \
      || REASONS+=("import ${module}: ${error##*$'\n'}")
  done
}

# Qt can refuse a binary at startup although ldd finds all its libraries.
check_kiosk() {
  if ! timeout 120 bash "${KIOSK_TEST}" > "${LOG}" 2>&1; then
    show_log "odio-kiosk smoke test"
    REASONS+=("its smoke test failed, see the log above")
  fi
}

test_package() {
  local package="$1"
  local -a installed=("${package}")
  if ! install_packages "odio/${package}"; then
    show_log "installing ${package}"
    REASONS+=("cannot be installed: $(grep -m 1 '^error:' "${LOG}" || echo "see the log above")")
    return 0
  fi

  check_libraries "${package}"
  check_modules "${package}"

  if [ "${package}" = odio-kiosk ]; then
    # Only the test needs python: by now, the package works without it.
    if ! pacman -Q python > /dev/null 2>&1; then
      installed+=(python)
    fi
    if install_packages --asdeps --needed python; then
      check_kiosk
    else
      show_log "installing python for the odio-kiosk smoke test"
      REASONS+=("python cannot be installed for its smoke test")
      installed=("${package}")
    fi
  fi

  # With its dependencies, which could hide one that the next package lacks.
  if ! pacman -Rns --noconfirm "${installed[@]}" > "${LOG}" 2>&1; then
    show_log "removing ${package}"
    REASONS+=("cannot be removed")
  fi
}

main() {
  case "${1:-}" in
    -h|--help) usage; return 0 ;;
  esac
  [ $# -eq 2 ] || { usage >&2; exit 2; }
  [ "$(id -u)" -eq 0 ] || die "run this as root in a disposable container"

  local site package reasons failed=0
  local -a packages
  site="$(realpath -- "$1")"
  KIOSK_TEST="$(realpath -- "$2")"
  [ -f "${KIOSK_TEST}" ] || die "not found: ${KIOSK_TEST}"
  read -ra PACMAN_OPTIONS <<< "${PACMAN_ARGS:-}"

  configure_pacman "${site}"
  mapfile -t packages < <(pacman -Slq odio)
  [ "${#packages[@]}" -eq "${EXPECTED_PACKAGES}" ] \
    || die "expected ${EXPECTED_PACKAGES} packages, found: ${packages[*]:-none}"

  for package in "${packages[@]}"; do
    REASONS=()
    test_package "${package}"
    if [ "${#REASONS[@]}" -eq 0 ]; then
      echo "ok ${package}"
    else
      reasons="$(printf '%s; ' "${REASONS[@]}")"
      echo "FAIL ${package}: ${reasons%; }"
      failed=$((failed + 1))
    fi
  done

  echo "$((${#packages[@]} - failed))/${#packages[@]} packages passed"
  [ "${failed}" -eq 0 ]
}

# The tests source this file to check its functions.
if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  main "$@"
fi
