#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests that need neither pacman nor the network.
# Tests are called by name, through run_tests.
# shellcheck disable=SC2317,SC2329
set -euo pipefail

# shellcheck source=tests/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

BUILD_REPO="${ROOT}/scripts/build-pacman-repo.sh"
PATH="${ROOT}/tests/bin:${PATH}"
unset GH_OWNER PACMAN_REPO FAKE_GH_ERROR

SNAPCAST_COMMIT=1111111111111111111111111111111111111111
PYTHON_COMMIT=2222222222222222222222222222222222222222

# ---------- fixtures ----------

setup_gh() {
  export FAKE_GH_DIR="${T}/gh"
  mkdir -p "${FAKE_GH_DIR}"
  : > "${FAKE_GH_DIR}/log"
}

write_pins() {
  cat > "${T}/pins.txt" <<PINS
# package commit version
snapcast         ${SNAPCAST_COMMIT}  0.35.0-1.1
python-snapcast  ${PYTHON_COMMIT}  2.3.6-1.1
PINS
}

release_json() { echo "${FAKE_GH_DIR}/api/repos/b0bbywan/$1/releases/$2.json"; }

# add_release <repo> <latest|tags/TAG> <tag> <asset>...
# Each asset is a small file holding its own name, with its real digest.
add_release() {
  local path assets tag="$3" name
  local -a entries=()
  path="$(release_json "$1" "$2")"
  assets="${FAKE_GH_DIR}/assets/b0bbywan/$1/${tag}"
  shift 3
  mkdir -p "$(dirname "${path}")" "${assets}"
  for name in "$@"; do
    echo "${name}" > "${assets}/${name}"
    entries+=("${name}=$(sha256sum < "${assets}/${name}" | cut -d' ' -f1)")
  done
  jq -n --arg tag "${tag}" '{
    tag_name: $tag, draft: false, prerelease: false,
    assets: [$ARGS.positional[] | split("=") | {
      name: .[0], state: "uploaded", digest: ("sha256:" + .[1]),
      url: ("https://api.github.com/assets/" + .[0])
    }]
  }' --args "${entries[@]}" > "${path}"
}

# edit_release <repo> <latest|tags/TAG> <jq filter>
edit_release() {
  local path
  path="$(release_json "$1" "$2")"
  jq "$3" "${path}" > "${path}.new"
  mv "${path}.new" "${path}"
}

add_snapcast_release() {
  add_release odio-pacman-repo tags/snapcast-0.35.0-1.1 snapcast-0.35.0-1.1 "$@"
}

add_python_snapcast_release() {
  add_release odio-pacman-repo tags/python-snapcast-2.3.6-1.1 python-snapcast-2.3.6-1.1 \
    python-snapcast-2.3.6-1.1-any.pkg.tar.zst
}

add_odio_releases() {
  add_release go-odio-api latest v0.19.1 odio-api_0.19.1_amd64.deb \
    odio-api-0.19.1-1-x86_64.pkg.tar.zst odio-api-0.19.1-1-aarch64.pkg.tar.zst
  add_release odioctl latest v0.4.3 \
    odioctl-0.4.3-1-x86_64.pkg.tar.zst odioctl-0.4.3-1-aarch64.pkg.tar.zst
  add_release go-mpd-discplayer latest v0.9.0 \
    mpd-discplayer-0.9.0-1-x86_64.pkg.tar.zst mpd-discplayer-0.9.0-1-aarch64.pkg.tar.zst
  add_release odio-qbz tags/v2.1.2 v2.1.2 \
    qbzd-2.1.2-1-x86_64.pkg.tar.zst qbzd-2.1.2-1-aarch64.pkg.tar.zst
  # Must be ignored: qbzd is pinned.
  add_release odio-qbz latest v2.2.0 \
    qbzd-2.2.0-1-x86_64.pkg.tar.zst qbzd-2.2.0-1-aarch64.pkg.tar.zst
  add_release odio-framebuffer-ui latest v2.0.1 \
    odio-kiosk-2.0.1-1-x86_64.pkg.tar.zst odio-kiosk-2.0.1-1-aarch64.pkg.tar.zst
  add_release snapclientmpris latest v1.3.1 snapclientmpris-1.3.1-1-any.pkg.tar.zst
  add_release mpd2mpris latest v0.13.1 mpd2mpris-0.13.1-1-any.pkg.tar.zst
}

add_all_releases() {
  add_odio_releases
  add_snapcast_release snapcast-0.35.0-1.1-x86_64.pkg.tar.zst snapcast-0.35.0-1.1-aarch64.pkg.tar.zst
  add_python_snapcast_release
}

ALL_PACKAGES="mpd-discplayer-0.9.0-1-aarch64.pkg.tar.zst
mpd-discplayer-0.9.0-1-x86_64.pkg.tar.zst
mpd2mpris-0.13.1-1-any.pkg.tar.zst
odio-api-0.19.1-1-aarch64.pkg.tar.zst
odio-api-0.19.1-1-x86_64.pkg.tar.zst
odio-kiosk-2.0.1-1-aarch64.pkg.tar.zst
odio-kiosk-2.0.1-1-x86_64.pkg.tar.zst
odioctl-0.4.3-1-aarch64.pkg.tar.zst
odioctl-0.4.3-1-x86_64.pkg.tar.zst
python-snapcast-2.3.6-1.1-any.pkg.tar.zst
qbzd-2.1.2-1-aarch64.pkg.tar.zst
qbzd-2.1.2-1-x86_64.pkg.tar.zst
snapcast-0.35.0-1.1-aarch64.pkg.tar.zst
snapcast-0.35.0-1.1-x86_64.pkg.tar.zst
snapclientmpris-1.3.1-1-any.pkg.tar.zst"

list_dir() { find "$1" -mindepth 1 -printf '%P\n' | LC_ALL=C sort; }

run_download() {
  run "${BUILD_REPO}" download --pins "${T}/pins.txt" --pkgs-dir "${T}/pkgs" "$@"
}

run_plan() { run "${BUILD_REPO}" plan --pins "${T}/pins.txt"; }

# ---------- plan ----------

plan_lists_missing_versions() {
  setup_gh; write_pins
  run_plan
  assert_succeeds
  assert_eq '[["snapcast","x86_64"],["snapcast","aarch64"],["python-snapcast","x86_64"]]' \
    "$(jq -c '[.include[]|[.package,.arch]]' <<< "${OUT}")"
  assert_eq '{"package":"snapcast","commit":"1111111111111111111111111111111111111111","version":"0.35.0-1.1","arch":"aarch64","runner":"ubuntu-24.04-arm","image":"menci/archlinuxarm:latest","pacman_args":"--disable-sandbox-filesystem"}' \
    "$(jq -c '.include[1]' <<< "${OUT}")"
  assert_eq '{"package":"python-snapcast","commit":"2222222222222222222222222222222222222222","version":"2.3.6-1.1","arch":"x86_64","runner":"ubuntu-latest","image":"archlinux:latest","pacman_args":""}' \
    "$(jq -c '.include[2]' <<< "${OUT}")"
  # GITHUB_OUTPUT takes one line.
  assert_eq 1 "$(wc -l < "${T}/stdout")"
}

plan_skips_published_versions() {
  setup_gh; write_pins
  add_snapcast_release snapcast-0.35.0-1.1-x86_64.pkg.tar.zst snapcast-0.35.0-1.1-aarch64.pkg.tar.zst
  add_python_snapcast_release
  run_plan
  assert_succeeds
  assert_eq '{"include":[]}' "${OUT}"
}

plan_rejects_incomplete_release() {
  setup_gh; write_pins
  add_snapcast_release snapcast-0.35.0-1.1-x86_64.pkg.tar.zst
  add_python_snapcast_release
  run_plan
  assert_fails
  assert_contains "${ERR}" snapcast-0.35.0-1.1
  assert_contains "${ERR}" aarch64
}

plan_fails_on_api_error() {
  setup_gh; write_pins
  export FAKE_GH_ERROR=1
  run_plan
  assert_fails
  assert_eq "" "${OUT}"
  assert_contains "${ERR}" "HTTP 503"
}

# expect_bad_pins <text expected on stderr> <line>...
expect_bad_pins() {
  local expected="$1"
  shift
  printf '%s\n' "# header" "$@" > "${T}/pins.txt"
  run_plan
  assert_fails
  assert_eq "" "${OUT}"
  assert_contains "${ERR}" "${expected}"
}

plan_rejects_bad_pins() {
  setup_gh
  local snapcast="snapcast ${SNAPCAST_COMMIT} 0.35.0-1.1"
  local python="python-snapcast ${PYTHON_COMMIT} 2.3.6-1.1"
  expect_bad_pins "pins.txt:2:" "snapcast ${SNAPCAST_COMMIT}" "${python}"
  expect_bad_pins "pins.txt:2:" "snapcast 79fa68648156 0.35.0-1.1" "${python}"
  expect_bad_pins "pins.txt:3:" "${snapcast}" "python-snapcast ${PYTHON_COMMIT} 2.3.6-1"
  expect_bad_pins "pins.txt:4:" "${snapcast}" "${python}" "foo ${PYTHON_COMMIT} 1.0-1.1"
  expect_bad_pins "pins.txt:4:" "${snapcast}" "${python}" "${snapcast}"
  expect_bad_pins "python-snapcast" "${snapcast}"
}

# ---------- download ----------

download_gets_all_packages() {
  setup_gh; write_pins; add_all_releases
  run_download
  assert_succeeds
  assert_eq "${ALL_PACKAGES}" "$(list_dir "${T}/pkgs")"
  assert_eq qbzd-2.1.2-1-x86_64.pkg.tar.zst "$(cat "${T}/pkgs/qbzd-2.1.2-1-x86_64.pkg.tar.zst")"
}

download_takes_highest_build() {
  setup_gh; write_pins; add_all_releases
  add_release odio-framebuffer-ui latest v2.0.1 \
    odio-kiosk-2.0.1-10-x86_64.pkg.tar.zst \
    odio-kiosk-2.0.1-9-x86_64.pkg.tar.zst \
    odio-kiosk-debug-2.0.1-10-x86_64.pkg.tar.zst \
    odio-kiosk-2.0.1-9-aarch64.pkg.tar.zst
  run_download
  assert_succeeds
  assert_eq "odio-kiosk-2.0.1-10-x86_64.pkg.tar.zst
odio-kiosk-2.0.1-9-aarch64.pkg.tar.zst" "$(list_dir "${T}/pkgs" | grep kiosk)"
}

download_ignores_incomplete_uploads() {
  setup_gh; write_pins; add_all_releases
  add_release odio-framebuffer-ui latest v2.0.1 \
    odio-kiosk-2.0.1-1-x86_64.pkg.tar.zst \
    odio-kiosk-2.0.1-2-x86_64.pkg.tar.zst \
    odio-kiosk-2.0.1-1-aarch64.pkg.tar.zst
  edit_release odio-framebuffer-ui latest '.assets[1].state = "starter"'
  run_download
  assert_succeeds
  assert_eq odio-kiosk-2.0.1-1-x86_64.pkg.tar.zst "$(list_dir "${T}/pkgs" | grep 'kiosk.*x86_64')"
}

download_reuses_valid_files() {
  setup_gh; write_pins; add_all_releases
  run_download
  assert_succeeds
  : > "${FAKE_GH_DIR}/log"
  run_download
  assert_succeeds
  assert_eq 0 "$(grep -c '^release download' "${FAKE_GH_DIR}/log" || true)"
  assert_eq "${ALL_PACKAGES}" "$(list_dir "${T}/pkgs")"
}

download_replaces_modified_file() {
  setup_gh; write_pins; add_all_releases
  run_download
  assert_succeeds
  echo tampered > "${T}/pkgs/odioctl-0.4.3-1-x86_64.pkg.tar.zst"
  : > "${FAKE_GH_DIR}/log"
  run_download
  assert_succeeds
  assert_eq odioctl-0.4.3-1-x86_64.pkg.tar.zst "$(cat "${T}/pkgs/odioctl-0.4.3-1-x86_64.pkg.tar.zst")"
  assert_eq 1 "$(grep -c '^release download' "${FAKE_GH_DIR}/log")"
}

download_removes_other_files() {
  local linked=odioctl-0.4.3-1-x86_64.pkg.tar.zst
  setup_gh; write_pins; add_all_releases
  mkdir -p "${T}/pkgs/subdir"
  touch "${T}/pkgs/subdir/file" "${T}/pkgs/.hidden" \
    "${T}/pkgs/odioctl-0.4.2-1-x86_64.pkg.tar.zst" "${T}/pkgs/${linked}.sig"
  # Valid contents, but behind a link that could change after the check.
  echo "${linked}" > "${T}/outside"
  ln -s "${T}/outside" "${T}/pkgs/${linked}"
  run_download
  assert_succeeds
  assert_eq "${ALL_PACKAGES}" "$(list_dir "${T}/pkgs")"
  [ ! -L "${T}/pkgs/${linked}" ] || fail "${linked} is still a symlink"
  assert_eq "${linked}" "$(cat "${T}/outside")"
}

download_rejects_bad_digest() {
  local file=odioctl-0.4.3-1-x86_64.pkg.tar.zst
  setup_gh; write_pins; add_all_releases
  echo tampered > "${FAKE_GH_DIR}/assets/b0bbywan/odioctl/v0.4.3/${file}"
  run_download
  assert_fails
  assert_contains "${ERR}" "${file}"
  [ ! -e "${T}/pkgs/${file}" ] || fail "the rejected file was kept"

  add_all_releases
  edit_release odioctl latest '.assets[0].digest = null'
  run_download
  assert_fails
  assert_contains "${ERR}" "${file}"
}

download_fails_if_arch_missing() {
  setup_gh; write_pins; add_all_releases
  add_release odioctl latest v0.4.3 odioctl-0.4.3-1-x86_64.pkg.tar.zst
  mkdir -p "${T}/pkgs"
  touch "${T}/pkgs/cached"
  run_download
  assert_fails
  assert_contains "${ERR}" odioctl
  assert_contains "${ERR}" aarch64
  # Nothing is changed unless every package is available.
  assert_eq cached "$(list_dir "${T}/pkgs")"
}

download_uses_aur_dir() {
  local file
  setup_gh; write_pins; add_odio_releases
  mkdir -p "${T}/aur"
  for file in snapcast-0.35.0-1.1-x86_64 snapcast-0.35.0-1.1-aarch64 python-snapcast-2.3.6-1.1-any; do
    echo "built ${file}" > "${T}/aur/${file}.pkg.tar.zst"
  done
  run_download --aur-dir "${T}/aur"
  assert_succeeds
  assert_eq "${ALL_PACKAGES}" "$(list_dir "${T}/pkgs")"
  assert_eq "built snapcast-0.35.0-1.1-aarch64" "$(cat "${T}/pkgs/snapcast-0.35.0-1.1-aarch64.pkg.tar.zst")"
}

# download deletes everything else in its directory. Runs on a copy.
download_refuses_to_clean_its_repository() {
  local dir
  setup_gh; write_pins; add_all_releases
  mkdir -p "${T}/parent/repo"
  cp -r "${ROOT}/scripts" "${T}/parent/repo/"
  ln -s parent/repo "${T}/link"
  for dir in "${T}/parent/repo" "${T}/parent" "${T}/link" "${T}/parent/repo/scripts/.."; do
    run "${T}/parent/repo/scripts/build-pacman-repo.sh" download --pins "${T}/pins.txt" --pkgs-dir "${dir}"
    assert_fails
    assert_contains "${ERR}" "contains this repository"
    [ -f "${T}/parent/repo/scripts/build-pacman-repo.sh" ] || fail "the repository was deleted"
  done
}

run_tests \
  plan_lists_missing_versions \
  plan_skips_published_versions \
  plan_rejects_incomplete_release \
  plan_fails_on_api_error \
  plan_rejects_bad_pins \
  download_gets_all_packages \
  download_takes_highest_build \
  download_ignores_incomplete_uploads \
  download_reuses_valid_files \
  download_replaces_modified_file \
  download_removes_other_files \
  download_rejects_bad_digest \
  download_fails_if_arch_missing \
  download_uses_aur_dir \
  download_refuses_to_clean_its_repository
