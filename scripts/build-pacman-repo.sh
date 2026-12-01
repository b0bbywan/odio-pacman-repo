#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause
#
# Build the Odio pacman repository from GitHub releases and pinned AUR
# packages.
#
# Subcommands:
#   pins        print the pinned AUR packages, once validated
#   plan        print the AUR builds whose version is not published yet
#   release     publish the AUR packages that were just built
#   download    fetch every package and check it against its release
#   build       sign the packages and create the pacman databases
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
  pins        Print the pinned AUR packages, once validated
  plan        Print the missing AUR builds as a GitHub Actions matrix
  release     Publish the AUR packages that were just built
  download    Fetch every package and check it against its release
  build       Sign the packages and create the pacman databases

Environment:
  GH_OWNER      GitHub owner of the repositories (default: b0bbywan)
  PACMAN_REPO   Repository holding the AUR releases (default: odio-pacman-repo)
  GH_TOKEN      Required by gh

Run 'build-pacman-repo.sh <subcommand> --help' for details.
EOF
}

# ---------- helpers ----------

declare -A PIN_COMMIT=() PIN_VERSION=()

# For directories that get emptied: refuse one that contains this repository.
require_outside_repository() {
  [[ "${ROOT}/" != "${1%/}/"* ]] \
    || die "$1 contains this repository, and would be emptied"
}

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

# ---------- pins ----------

cmd_pins_help() {
  cat <<EOF
Usage: build-pacman-repo.sh pins [--pins <FILE>]

Validates the pins, then prints one "<package> <commit> <version>" line for
each of them.

Options:
  --pins FILE   Pinned AUR packages (default: aur/pins.txt)
EOF
}

cmd_pins() {
  local pins="${PINS_DEFAULT}" entry name repo
  while [ $# -gt 0 ]; do
    case "$1" in
      --pins)    [ $# -ge 2 ] || die "pins: $1 requires a value"; pins="$2"; shift 2 ;;
      -h|--help) cmd_pins_help; return 0 ;;
      *) die "pins: unknown option: $1" ;;
    esac
  done

  load_pins "${pins}"
  for entry in "${PACKAGES[@]}"; do
    IFS=: read -r name repo _ _ <<< "${entry}"
    if [ "${repo}" = AUR ]; then
      echo "${name} ${PIN_COMMIT[${name}]} ${PIN_VERSION[${name}]}"
    fi
  done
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

# ---------- release ----------

cmd_release_help() {
  cat <<EOF
Usage: build-pacman-repo.sh release --artifacts-dir <DIR> [--pins <FILE>]

Creates one GitHub release for each pinned AUR version that has none, with
all its files. Never changes an existing release, and creates none if a file
is missing.

Options:
  --artifacts-dir DIR   Build artifacts, each in its own directory, named
                        aur-<package>-<arch> (required)
  --pins FILE           Pinned AUR packages (default: aur/pins.txt)

Environment:
  GITHUB_SHA   Commit to tag (required)
EOF
}

# Set BUILT_FILES to the files of an AUR package. Each one must come from its
# own artifact, so that a build cannot provide the file of another package.
#   $1 artifacts directory   $2 package
find_built_files() {
  local name="$2" archs arch artifact path
  archs="$(aur_archs "${name}")"
  BUILT_FILES=()
  for arch in ${archs}; do
    artifact="aur-${name}-${arch}"
    # "any" packages are built on x86_64, see plan.
    [ "${arch}" != any ] || artifact="aur-${name}-x86_64"
    path="$1/${artifact}/${name}-${PIN_VERSION[${name}]}-${arch}.pkg.tar.zst"
    { [ -f "${path}" ] && [ ! -L "${path}" ]; } || die "${name}: missing ${path}"
    BUILT_FILES+=("${path}")
  done
}

cmd_release() {
  local pins="${PINS_DEFAULT}" artifacts=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --artifacts-dir) [ $# -ge 2 ] || die "release: $1 requires a value"; artifacts="$2"; shift 2 ;;
      --pins)          [ $# -ge 2 ] || die "release: $1 requires a value"; pins="$2"; shift 2 ;;
      -h|--help)       cmd_release_help; return 0 ;;
      *) die "release: unknown option: $1" ;;
    esac
  done
  [ -n "${artifacts}" ] || die "release: --artifacts-dir is required"
  [ -n "${GITHUB_SHA:-}" ] || die "release: GITHUB_SHA is not set"

  load_pins "${pins}"

  # First check every file, so that nothing is published if one is missing.
  local entry name repo state tag
  local -a missing=() BUILT_FILES=()
  for entry in "${PACKAGES[@]}"; do
    IFS=: read -r name repo _ _ <<< "${entry}"
    [ "${repo}" = AUR ] || continue
    state="$(aur_status "${name}")" || exit 1
    if [ "${state}" = missing ]; then
      find_built_files "${artifacts}" "${name}"
      missing+=("${name}")
    fi
  done

  for name in "${missing[@]}"; do
    tag="${name}-${PIN_VERSION[${name}]}"
    find_built_files "${artifacts}" "${name}"
    echo "creating release ${tag}"
    gh release create "${tag}" "${BUILT_FILES[@]}" \
      --repo "${GH_OWNER}/${PACMAN_REPO}" --target "${GITHUB_SHA}" \
      --title "${tag}" --latest=false \
      --notes "Built from AUR commit https://aur.archlinux.org/cgit/aur.git/commit/?h=${name}&id=${PIN_COMMIT[${name}]}"
  done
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
  require_outside_repository "${pkgs_dir}"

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

# ---------- build ----------

cmd_build_help() {
  cat <<EOF
Usage: build-pacman-repo.sh build --gpg-key-id <FINGERPRINT> [options]

Creates <site-dir>/<arch>/ for x86_64 and aarch64, with the signed packages
and an unsigned "odio" database, and exports the public key to key.gpg. Then
verifies every signature and the contents of both databases.

Needs repo-add and bsdtar, from Arch. <site-dir> IS DELETED FIRST.

Options:
  --gpg-key-id FPR   Signing key, without a passphrase (required)
  --pkgs-dir DIR     Packages from 'download' (default: ./pkgs)
  --site-dir DIR     Output directory (default: ./site)
EOF
}

# Print the only file of a package for an architecture. Its metadata must
# match its name, or a file could bring in another package.
#   $1 directory   $2 package   $3 arch
find_package() {
  local path version info expected
  local -a found=()
  for path in "$1/$2-"*"-$3.pkg.tar.zst"; do
    version="${path##*/"$2"-}"
    version="${version%"-$3.pkg.tar.zst"}"
    if [ -f "${path}" ] && [ ! -L "${path}" ] && [[ "${version}" =~ ^[^-]+-[^-]+$ ]]; then
      found+=("${path}")
    fi
  done
  [ "${#found[@]}" -eq 1 ] \
    || die "$2: expected one $3 package in $1, found ${#found[@]}"

  path="${found[0]}"
  info="$(bsdtar -xOqf "${path}" .PKGINFO)" || die "cannot read ${path##*/}"
  expected="$(awk -F ' = ' '
    $1 == "pkgname" || $1 == "pkgver" || $1 == "arch" { value[$1] = value[$1] $2 }
    END { print value["pkgname"] "-" value["pkgver"] "-" value["arch"] ".pkg.tar.zst" }
  ' <<< "${info}")"
  [ "${path##*/}" = "${expected}" ] \
    || die "${path##*/} contains ${expected%.pkg.tar.zst}"
  echo "${path}"
}

# Verify the site as a client would, with nothing but its key.gpg.
verify_site() {
  local site_dir="$1" names="$2" home arch path found
  home="$(mktemp -d)"
  gpg --homedir "${home}" --batch --quiet --import "${site_dir}/key.gpg"
  for arch in x86_64 aarch64; do
    for path in "${site_dir}/${arch}"/*.pkg.tar.zst; do
      gpg --homedir "${home}" --batch --quiet --verify "${path}.sig" "${path}" \
        || die "bad signature: ${path}"
    done
    found="$(bsdtar -xOf "${site_dir}/${arch}/odio.db" '*/desc' \
      | awk '/^%NAME%$/ { getline; print }' | LC_ALL=C sort)"
    [ "${found}" = "${names}" ] \
      || die "unexpected packages in the ${arch} database: ${found//$'\n'/ }"
  done
  gpgconf --homedir "${home}" --kill all
  rm -rf -- "${home}"
}

cmd_build() {
  local key="" pkgs_dir="./pkgs" site_dir="./site"
  while [ $# -gt 0 ]; do
    case "$1" in
      --gpg-key-id) [ $# -ge 2 ] || die "build: $1 requires a value"; key="$2"; shift 2 ;;
      --pkgs-dir)   [ $# -ge 2 ] || die "build: $1 requires a value"; pkgs_dir="$2"; shift 2 ;;
      --site-dir)   [ $# -ge 2 ] || die "build: $1 requires a value"; site_dir="$2"; shift 2 ;;
      -h|--help)    cmd_build_help; return 0 ;;
      *) die "build: unknown option: $1" ;;
    esac
  done
  [ -n "${key}" ] || die "build: --gpg-key-id is required"

  local tool
  for tool in repo-add bsdtar gpg; do
    command -v "${tool}" > /dev/null || die "build: ${tool} not found in PATH"
  done

  pkgs_dir="$(realpath -- "${pkgs_dir}")"
  site_dir="$(realpath -m -- "${site_dir}")"
  require_outside_repository "${site_dir}"
  [[ "${pkgs_dir}/" != "${site_dir%/}/"* ]] \
    || die "${site_dir} contains the packages, and would be deleted"

  # First check every package, so that nothing is signed if one is wrong.
  local entry name archs arch path names=""
  local -a x86_64=() aarch64=()
  for entry in "${PACKAGES[@]}"; do
    IFS=: read -r name _ _ archs <<< "${entry}"
    names+="${name}"$'\n'
    for arch in ${archs}; do
      path="$(find_package "${pkgs_dir}" "${name}" "${arch}")" || exit 1
      case "${arch}" in
        x86_64)  x86_64+=("${path}") ;;
        aarch64) aarch64+=("${path}") ;;
        any)     x86_64+=("${path}"); aarch64+=("${path}") ;;
      esac
    done
  done
  names="$(LC_ALL=C sort <<< "${names%$'\n'}")"

  rm -rf -- "${site_dir}"
  mkdir -p "${site_dir}/x86_64" "${site_dir}/aarch64"
  cp -- "${x86_64[@]}" "${site_dir}/x86_64/"
  cp -- "${aarch64[@]}" "${site_dir}/aarch64/"

  local dir file
  for arch in x86_64 aarch64; do
    dir="${site_dir}/${arch}"
    for path in "${dir}"/*.pkg.tar.zst; do
      gpg --batch --yes --no-armor --local-user "${key}" --detach-sign "${path}"
    done

    repo-add --quiet "${dir}/odio.db.tar.gz" "${dir}"/*.pkg.tar.zst
    # GitHub Pages does not serve symlinks.
    for file in odio.db odio.files; do
      cp --remove-destination -- "${dir}/${file}.tar.gz" "${dir}/${file}"
    done
  done

  gpg --batch --armor --export "${key}" > "${site_dir}/key.gpg"
  verify_site "${site_dir}" "${names}"
}

# ---------- dispatch ----------

case "${1:-}" in
  pins|plan|release|download|build)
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
