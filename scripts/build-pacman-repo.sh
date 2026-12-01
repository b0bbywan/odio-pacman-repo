#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause
#
# Build the Odio pacman repository from GitHub releases and pinned AUR
# packages.
#
# Subcommands:
#   plan        print the AUR builds whose version is not published yet
#
# Run `build-pacman-repo.sh <subcommand> --help` for per-subcommand options.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

# Each entry is "name:repo:ref:archs".
#   repo   repository under GH_OWNER, or AUR for a package built from its pin
#   ref    "latest" or a fixed release tag; empty for AUR packages
# qbzd is pinned: its tag workflow only publishes .deb files.
PACKAGES=(
  "odio-api:go-odio-api:latest:x86_64 aarch64"
  "odioctl:odioctl:latest:x86_64 aarch64"
  "mpd-discplayer:go-mpd-discplayer:latest:x86_64 aarch64"
  "qbzd:odio-qbz:v2.1.2:x86_64 aarch64"
  "odio-kiosk:odio-framebuffer-ui:latest:x86_64 aarch64"
  "snapclientmpris:snapclientmpris:latest:any"
  "mpd2mpris:mpd2mpris:latest:any"
  "snapcast:AUR::x86_64 aarch64"
  "python-snapcast:AUR::any"
)

GH_OWNER="${GH_OWNER:-b0bbywan}"
# Holds the releases of the AUR packages.
PACMAN_REPO="${PACMAN_REPO:-odio-pacman-repo}"
PINS_DEFAULT="${ROOT}/aur/pins.txt"

die() { echo "error: $*" >&2; exit 1; }

usage() {
  cat <<EOF
Usage: build-pacman-repo.sh <subcommand> [options]

Subcommands:
  plan        Print the missing AUR builds as a GitHub Actions matrix

Environment:
  GH_OWNER      GitHub owner of the repositories (default: b0bbywan)
  PACMAN_REPO   Repository holding the AUR releases (default: odio-pacman-repo)
  GH_TOKEN      Required by gh

Run 'build-pacman-repo.sh <subcommand> --help' for details.
EOF
}

# ---------- helpers ----------

declare -A PIN_COMMIT=() PIN_VERSION=()

# Print the architectures of an AUR package. Returns 1 for any other name.
aur_archs() {
  local entry name repo archs
  for entry in "${PACKAGES[@]}"; do
    IFS=: read -r name repo _ archs <<< "${entry}"
    if [ "${repo}" = AUR ] && [ "${name}" = "$1" ]; then
      echo "${archs}"
      return 0
    fi
  done
  return 1
}

# Read and validate a pins file into PIN_COMMIT and PIN_VERSION.
load_pins() {
  local file="$1" line name commit version extra entry repo where number=0
  [ -f "${file}" ] || die "pins file not found: ${file}"

  while IFS= read -r line || [ -n "${line}" ]; do
    number=$((number + 1))
    where="${file}:${number}:"
    read -r name commit version extra <<< "${line%%#*}"
    [ -n "${name}" ] || continue

    { [ -n "${version}" ] && [ -z "${extra}" ]; } \
      || die "${where} expected '<package> <commit> <version>'"
    aur_archs "${name}" > /dev/null || die "${where} unknown AUR package: ${name}"
    [ -z "${PIN_COMMIT[${name}]:-}" ] || die "${where} ${name} is pinned twice"
    [[ "${commit}" =~ ^[0-9a-f]{40}$ ]] \
      || die "${where} not a full commit hash: ${commit}"
    [[ "${version}" =~ ^[^-]+-[0-9]+\.[0-9]+$ ]] \
      || die "${where} not a <pkgver>-<pkgrel>.<rebuild> version: ${version}"

    PIN_COMMIT["${name}"]="${commit}"
    PIN_VERSION["${name}"]="${version}"
  done < "${file}"

  for entry in "${PACKAGES[@]}"; do
    IFS=: read -r name repo _ _ <<< "${entry}"
    [ "${repo}" != AUR ] || [ -n "${PIN_COMMIT[${name}]:-}" ] \
      || die "${file}: no pin for ${name}"
  done
}

# Print a published release as JSON, or nothing if it does not exist. Any
# error other than a 404 is fatal: an outage must not look like a missing
# release.
#   $1 repo (under GH_OWNER)   $2 "latest" or "tags/<tag>"
fetch_release() {
  local path="repos/${GH_OWNER}/$1/releases/$2" errors json message status=0
  errors="$(mktemp)"
  json="$(gh api "${path}" 2> "${errors}")" || status=$?
  message="$(cat "${errors}")"
  rm -f "${errors}"

  if [ "${status}" -eq 0 ]; then
    printf '%s\n' "${json}"
  elif [[ "${message}" != *"(HTTP 404)"* ]]; then
    die "cannot read ${path}: ${message}"
  fi
}

# Print "published" or "missing" for the pinned version of an AUR package. A
# release without all its files is fatal, as releases are never modified.
aur_status() {
  local name="$1" tag archs arch json file
  tag="${name}-${PIN_VERSION[${name}]}"
  archs="$(aur_archs "${name}")"
  json="$(fetch_release "${PACMAN_REPO}" "tags/${tag}")" || exit 1
  if [ -z "${json}" ]; then
    echo missing
    return 0
  fi

  for arch in ${archs}; do
    file="${tag}-${arch}.pkg.tar.zst"
    jq -e --arg file "${file}" \
      'any(.assets[]; .name == $file and .state == "uploaded")' \
      <<< "${json}" > /dev/null \
      || die "release ${tag} has no ${file}: delete it or bump the rebuild number"
  done
  echo published
}

# ---------- plan ----------

cmd_plan_help() {
  cat <<EOF
Usage: build-pacman-repo.sh plan [--pins <FILE>]

Prints one line of JSON, a GitHub Actions matrix with one entry per build of
each pinned AUR version that has no release yet. Never contacts the AUR.

Options:
  --pins FILE   Pinned AUR packages (default: aur/pins.txt)
EOF
}

cmd_plan() {
  local pins="${PINS_DEFAULT}"
  while [ $# -gt 0 ]; do
    case "$1" in
      --pins)    [ $# -ge 2 ] || die "plan: $1 requires a value"; pins="$2"; shift 2 ;;
      -h|--help) cmd_plan_help; return 0 ;;
      *) die "plan: unknown option: $1" ;;
    esac
  done

  load_pins "${pins}"

  local entry name repo archs arch state runner image pacman_args builds=""
  for entry in "${PACKAGES[@]}"; do
    IFS=: read -r name repo _ archs <<< "${entry}"
    [ "${repo}" = AUR ] || continue
    state="$(aur_status "${name}")" || exit 1
    [ "${state}" = missing ] || continue

    for arch in ${archs}; do
      case "${arch}" in
        # The official image is x86_64 only. In the Arch Linux ARM one, pacman's
        # download sandbox cannot apply its Landlock ruleset.
        aarch64)
          runner=ubuntu-24.04-arm
          image=menci/archlinuxarm:latest
          pacman_args=--disable-sandbox-filesystem
          ;;
        # "any" packages are built once, on x86_64.
        *)
          arch=x86_64
          runner=ubuntu-latest
          image=archlinux:latest
          pacman_args=""
          ;;
      esac
      builds+="$(jq -cn \
        --arg package "${name}" \
        --arg commit "${PIN_COMMIT[${name}]}" \
        --arg version "${PIN_VERSION[${name}]}" \
        --arg arch "${arch}" \
        --arg runner "${runner}" \
        --arg image "${image}" \
        --arg pacman_args "${pacman_args}" \
        '$ARGS.named')"$'\n'
    done
  done

  jq -cs '{include: .}' <<< "${builds}"
}

# ---------- dispatch ----------

case "${1:-}" in
  plan)
    cmd="$1"; shift
    "cmd_${cmd}" "$@"
    ;;
  -h|--help|"")
    usage
    ;;
  *)
    echo "unknown subcommand: $1" >&2
    usage
    exit 2
    ;;
esac
