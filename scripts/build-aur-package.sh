#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause
#
# Build one AUR package at a pinned commit. Runs AUR code: only use it in a
# disposable container without secrets.

set -euo pipefail

SELF="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/$(basename "${BASH_SOURCE[0]}")"
AUR_URL="https://aur.archlinux.org"

die() { echo "error: $*" >&2; exit 1; }

usage() {
  cat <<EOF
Usage: build-aur-package.sh <package> <commit> <version> <out-dir>
       build-aur-package.sh --prepare <recipe-dir> <package> <version>

Builds <package> from its AUR recipe at <commit>, and writes
<package>-<version>-<arch>.pkg.tar.zst to <out-dir>. Run it as root in a
disposable Arch container: the build itself runs as the user "builder".

<version> is <pkgver>-<pkgrel>.<rebuild>, where the recipe must be at
<pkgver>-<pkgrel>.

With --prepare, only checks and edits the recipe. Must not run as root.

Environment:
  PACMAN_ARGS   Extra pacman options, separated by spaces
EOF
}

# ---------- prepare ----------

# Print the values of a field of the recipe in the current directory.
recipe_field() {
  local srcinfo
  srcinfo="$(makepkg --printsrcinfo)" || die "cannot read the recipe"
  sed -n "s/^[[:space:]]*$1 = //p" <<< "${srcinfo}"
}

recipe_version() {
  local pkgver pkgrel
  pkgver="$(recipe_field pkgver)"
  pkgrel="$(recipe_field pkgrel)"
  echo "${pkgver}-${pkgrel}"
}

prepare() {
  local dir="$1" package="$2" version="$3" found minor
  local python_line="depends=('python')"
  [ "$(id -u)" -ne 0 ] || die "--prepare reads the recipe, do not run it as root"
  cd "${dir}"

  # Check everything before the first edit.
  found="$(recipe_version)"
  [ "${found}" = "${version%.*}" ] \
    || die "${package}: the recipe is at ${found}, the pin expects ${version%.*}"
  [ "$(grep -c '^pkgrel=' PKGBUILD)" = 1 ] \
    || die "${package}: expected exactly one pkgrel= line"
  if [ "${package}" = python-snapcast ]; then
    [ "$(grep -cxF "${python_line}" PKGBUILD)" = 1 ] \
      || die "${package}: expected exactly one line: ${python_line}"
  fi

  sed -i "s/^pkgrel=.*/pkgrel=${version##*-}/" PKGBUILD

  # Python modules are installed for one minor version. The recipe does not
  # declare packaging, which snapcast.control imports.
  if [ "${package}" = python-snapcast ]; then
    minor="$(python3 -c 'import sys; print(sys.version_info.minor)')"
    sed -i "s/^${python_line}\$/depends=('python>=3.${minor}' 'python<3.$((minor + 1))' 'python-packaging')/" PKGBUILD
  fi

  found="$(recipe_version)"
  [ "${found}" = "${version}" ] \
    || die "${package}: the edited recipe is at ${found}, expected ${version}"
}

# ---------- build ----------

as_builder() {
  setpriv --reuid=builder --regid=builder --init-groups \
    env HOME=/home/builder "$@"
}

build() {
  local package="$1" commit="$2" version="$3" out="$4"
  local work="/home/builder/${package}" srcinfo arch name
  local -a pacman_args deps built
  [ "$(id -u)" -eq 0 ] || die "run this as root in a disposable container"
  read -ra pacman_args <<< "${PACMAN_ARGS:-}"

  pacman -Syu --noconfirm --needed "${pacman_args[@]}" base-devel git python
  id builder > /dev/null 2>&1 || useradd -m builder

  as_builder git clone --quiet "${AUR_URL}/${package}.git" "${work}"
  as_builder git -C "${work}" checkout --quiet --detach "${commit}"
  as_builder bash "${SELF}" --prepare "${work}" "${package}" "${version}"

  # shellcheck disable=SC2016
  srcinfo="$(as_builder bash -c 'cd "$1" && makepkg --printsrcinfo' _ "${work}")"
  mapfile -t deps < <(sed -nE 's/^[[:space:]]*(make|check)?depends = //p' <<< "${srcinfo}")
  if [ "${#deps[@]}" -gt 0 ]; then
    # The recipe controls these names: without --, one could be an option.
    pacman -S --noconfirm --needed --asdeps "${pacman_args[@]}" -- "${deps[@]}"
  fi

  mkdir -p /etc/makepkg.conf.d
  echo "OPTIONS+=('!debug')" > /etc/makepkg.conf.d/zz-odio.conf
  # Arch Linux ARM may default to .pkg.tar.xz.
  # shellcheck disable=SC2016
  as_builder env PKGEXT=.pkg.tar.zst bash -c 'cd "$1" && makepkg --noconfirm' _ "${work}"

  arch="$(uname -m)"
  if grep -qE '^[[:space:]]*arch = any$' <<< "${srcinfo}"; then
    arch=any
  fi
  name="${package}-${version}-${arch}.pkg.tar.zst"
  mapfile -t built < <(find "${work}" -maxdepth 1 -name '*.pkg.tar*' -printf '%f\n')
  { [ "${#built[@]}" -eq 1 ] && [ "${built[0]}" = "${name}" ]; } \
    || die "expected only ${name}, got: ${built[*]:-nothing}"

  mkdir -p "${out}"
  # Not read as root, which could follow a symlink to any file.
  if ! as_builder cat "${work}/${name}" > "${out}/${name}"; then
    rm -f "${out}/${name}"
    die "cannot read ${name} as builder"
  fi
}

# ---------- dispatch ----------

main() {
  case "${1:-}" in
    -h|--help)
      usage
      ;;
    --prepare)
      [ $# -eq 4 ] || { usage >&2; exit 2; }
      shift
      prepare "$@"
      ;;
    *)
      [ $# -eq 4 ] || { usage >&2; exit 2; }
      build "$@"
      ;;
  esac
}

main "$@"
