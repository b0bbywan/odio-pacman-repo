#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause
#
# Build the Odio pacman repository from GitHub releases and pinned AUR
# packages.
#
# Subcommands:
#   plan        print the AUR builds whose version is not published yet
#   download    fetch every package and check it against its release
#
# Run `build-pacman-repo.sh <subcommand> --help` for per-subcommand options.

set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"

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
  download    Fetch every package and check it against its release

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

# Print "<file> <digest>" for the highest build of a package, or nothing. The
# version and release have no "-" of their own, which excludes debug packages.
#   $1 release JSON   $2 package   $3 arch   $4 exact version (optional)
select_asset() {
  jq -r --arg prefix "$2-" --arg suffix "-$3.pkg.tar.zst" --arg version "${4:-}" '
    .assets[]
    | select(.state == "uploaded")
    | select((.name | startswith($prefix)) and (.name | endswith($suffix)))
    | (.name | ltrimstr($prefix) | rtrimstr($suffix)) as $found
    | select($found | test("^[A-Za-z0-9._+]+-[0-9.]+$"))
    | select($version == "" or $found == $version)
    | "\(.name) \(.digest)"
  ' <<< "$1" | sort -V | tail -n 1
}

# Print "published" or "missing" for the pinned version of an AUR package. A
# release without all its files is fatal, as releases are never modified.
aur_status() {
  local name="$1" tag archs arch json asset
  tag="${name}-${PIN_VERSION[${name}]}"
  archs="$(aur_archs "${name}")"
  json="$(fetch_release "${PACMAN_REPO}" "tags/${tag}")" || exit 1
  if [ -z "${json}" ]; then
    echo missing
    return 0
  fi

  for arch in ${archs}; do
    asset="$(select_asset "${json}" "${name}" "${arch}" "${PIN_VERSION[${name}]}")"
    [ -n "${asset}" ] \
      || die "release ${tag} has no ${arch} package: delete it or bump the rebuild number"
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

# ---------- download ----------

cmd_download_help() {
  cat <<EOF
Usage: build-pacman-repo.sh download [options]

Fetches the packages listed in this script: the latest final release of each
odio package (or its pinned tag), and the pinned version of each AUR package.
Fails without changing anything if one of them is missing.

Files already in --pkgs-dir are not trusted: each one is kept only if it
matches the SHA-256 digest of its release asset. EVERYTHING ELSE IN THAT
DIRECTORY IS DELETED.

Options:
  --pins FILE      Pinned AUR packages (default: aur/pins.txt)
  --pkgs-dir DIR   Output directory (default: ./pkgs)
  --aur-dir DIR    Use the AUR packages in DIR rather than their releases
EOF
}

# True if a file is a regular file that matches a "sha256:<hex>" digest.
matches_digest() {
  local sum
  [ -f "$1" ] && [ ! -L "$1" ] || return 1
  sum="$(sha256sum < "$1")" || return 1
  [ "sha256:${sum%% *}" = "$2" ]
}

cmd_download() {
  local pins="${PINS_DEFAULT}" pkgs_dir="./pkgs" aur_dir=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --pins)     [ $# -ge 2 ] || die "download: $1 requires a value"; pins="$2"; shift 2 ;;
      --pkgs-dir) [ $# -ge 2 ] || die "download: $1 requires a value"; pkgs_dir="$2"; shift 2 ;;
      --aur-dir)  [ $# -ge 2 ] || die "download: $1 requires a value"; aur_dir="$2"; shift 2 ;;
      -h|--help)  cmd_download_help; return 0 ;;
      *) die "download: unknown option: $1" ;;
    esac
  done

  pkgs_dir="$(realpath -m -- "${pkgs_dir}")"
  [[ "${ROOT}/" != "${pkgs_dir%/}/"* ]] \
    || die "download: ${pkgs_dir} contains this repository, and would be emptied"

  load_pins "${pins}"

  # First find every package, so that nothing changes if one is missing.
  local entry name repo ref archs arch version json tag asset file digest
  local -a wanted=()
  for entry in "${PACKAGES[@]}"; do
    IFS=: read -r name repo ref archs <<< "${entry}"
    version="" json=""
    if [ "${repo}" = AUR ]; then
      repo="${PACMAN_REPO}"
      version="${PIN_VERSION[${name}]}"
      ref="${name}-${version}"
    fi

    for arch in ${archs}; do
      file="${name}-${version}-${arch}.pkg.tar.zst"
      if [ -n "${version}" ] && [ -n "${aur_dir}" ] && [ -f "${aur_dir}/${file}" ]; then
        wanted+=("local - ${file} -")
        continue
      fi

      if [ -z "${json}" ]; then
        [ "${ref}" = latest ] || ref="tags/${ref}"
        json="$(fetch_release "${repo}" "${ref}")" || exit 1
        [ -n "${json}" ] || die "${name}: no release ${ref} in ${repo}"
        tag="$(jq -r .tag_name <<< "${json}")"
      fi
      asset="$(select_asset "${json}" "${name}" "${arch}" "${version}")"
      [ -n "${asset}" ] || die "${name}: release ${tag} of ${repo} has no ${arch} package"
      read -r file digest <<< "${asset}"
      [[ "${digest}" =~ ^sha256:[0-9a-f]{64}$ ]] \
        || die "${name}: no SHA-256 digest for ${file}"
      wanted+=("${repo} ${tag} ${file} ${digest}")
    done
  done

  mkdir -p "${pkgs_dir}"
  local item path
  local -A keep=()
  for item in "${wanted[@]}"; do
    read -r repo tag file digest <<< "${item}"
    keep["${file}"]=1
    path="${pkgs_dir}/${file}"

    if [ "${repo}" = local ]; then
      echo "using ${file} from ${aur_dir}"
      rm -rf -- "${path}"
      cp -- "${aur_dir}/${file}" "${path}"
    elif matches_digest "${path}" "${digest}"; then
      echo "cached ${file}"
    else
      echo "downloading ${file} (${repo} ${tag})"
      rm -rf -- "${path}"
      gh release download "${tag}" --repo "${GH_OWNER}/${repo}" \
        --pattern "${file}" --dir "${pkgs_dir}" --clobber
      if ! matches_digest "${path}" "${digest}"; then
        rm -rf -- "${path}"
        die "${file} does not match the digest of its release asset"
      fi
    fi
  done

  while IFS= read -r -d '' path; do
    if [ -z "${keep[${path##*/}]:-}" ]; then
      echo "removing ${path##*/}"
      rm -rf -- "${path}"
    fi
  done < <(find "${pkgs_dir}" -mindepth 1 -maxdepth 1 -print0)
}

# ---------- dispatch ----------

case "${1:-}" in
  plan|download)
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
