#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause
#
# Open an issue when the AUR recipe of a pinned package has a new commit.
# Only reads the commit hash: no AUR code is downloaded or run.

set -euo pipefail

SCRIPTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
AUR_BASE_URL="${AUR_BASE_URL:-https://aur.archlinux.org}"
REPOSITORY="${GH_OWNER:-b0bbywan}/${PACMAN_REPO:-odio-pacman-repo}"

die() { echo "error: $*" >&2; exit 1; }

usage() {
  cat <<EOF
Usage: watch-aur.sh [PINS_FILE]

Opens one issue for each new AUR commit, unless there already is one for that
commit, open or closed. An unreachable AUR repository is only a warning.

Environment:
  GH_OWNER, PACMAN_REPO   Where to open issues (default: b0bbywan/odio-pacman-repo)
  AUR_BASE_URL            Default: https://aur.archlinux.org
  GH_TOKEN                Required by gh, with issues: write
EOF
}

# Print the HEAD commit of an AUR package. Returns 1 if it cannot be read.
aur_head() {
  local output
  output="$(GIT_TERMINAL_PROMPT=0 timeout 60 \
    git ls-remote "${AUR_BASE_URL}/$1.git" HEAD)" || return 1
  output="${output%%[[:space:]]*}"
  [[ "${output}" =~ ^[0-9a-f]{40}$ ]] || return 1
  echo "${output}"
}

check_package() {
  local name="$1" commit="$2" version="$3" head title issues
  if ! head="$(aur_head "${name}")"; then
    echo "::warning::cannot read the AUR repository of ${name}"
    return 0
  fi
  if [ "${head}" = "${commit}" ]; then
    echo "${name} is up to date"
    return 0
  fi

  title="AUR update: ${name} ${head}"
  # Not --search: its index can lag behind.
  issues="$(gh issue list --repo "${REPOSITORY}" --state all --limit 1000 --json title)" \
    || die "cannot list the issues of ${REPOSITORY}"
  if jq -e --arg title "${title}" 'any(.[]; .title == $title)' <<< "${issues}" > /dev/null; then
    echo "${name}: there already is an issue for ${head}"
    return 0
  fi

  gh issue create --repo "${REPOSITORY}" --title "${title}" --body "\
The AUR recipe of \`${name}\` has changed since the pinned commit (published as \`${version}\`).

1. Review the [changes](https://aur.archlinux.org/cgit/aur.git/diff/?h=${name}&id=${head}&id2=${commit}).
2. Update its line in \`aur/pins.txt\` in a pull request. If the recipe's version did not change, bump the rebuild number."
}

main() {
  local pins_file="" name commit version pins
  case "${1:-}" in
    -h|--help) usage; return 0 ;;
  esac
  [ $# -le 1 ] || { usage >&2; exit 2; }
  pins_file="${1:-${SCRIPTS}/../aur/pins.txt}"

  pins="$("${SCRIPTS}/build-pacman-repo.sh" pins --pins "${pins_file}")"
  while read -r name commit version; do
    check_package "${name}" "${commit}" "${version}"
  done <<< "${pins}"
}

main "$@"
