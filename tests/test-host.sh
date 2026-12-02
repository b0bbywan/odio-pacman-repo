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
SETUP_KEY="${ROOT}/scripts/setup-signing-key.sh"
WATCH_AUR="${ROOT}/scripts/watch-aur.sh"
RENDER_SITE="${ROOT}/scripts/render-site.sh"
unset GH_OWNER PACMAN_REPO FAKE_GH_ERROR GPG_PRIVATE_KEY GITHUB_SHA AUR_BASE_URL
# Not the maintainer's git settings, such as commit signing.
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_SYSTEM=/dev/null
# Tests that use gpg set their own, so none can reach the real keyring.
export GNUPGHOME=/nonexistent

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

# ---------- setup-signing-key.sh ----------

# new_gnupghome <name>: use an empty GnuPG directory.
new_gnupghome() {
  export GNUPGHOME="${T}/$1"
  mkdir -m 700 "${GNUPGHOME}"
}

# Create a key in the current GNUPGHOME.
create_key() {
  gpg --batch --quiet --passphrase '' --quick-gen-key "$1" ed25519 sign 1d 2> /dev/null
}

fingerprints() {
  gpg --batch --with-colons --list-secret-keys 2> /dev/null | awk -F: '$1 == "fpr" { print $10 }'
}

stop_agents() {
  local home
  for home in "${T}"/gnupg-*; do
    gpgconf --homedir "${home}" --kill all
  done
}

key_accepts_expected() {
  local expected
  new_gnupghome gnupg-source
  create_key one@example.com
  expected="$(fingerprints)"
  GPG_PRIVATE_KEY="$(gpg --batch --armor --export-secret-keys)"
  export GPG_PRIVATE_KEY
  new_gnupghome gnupg-target
  run "${SETUP_KEY}" --expect "${expected}"
  assert_succeeds
  assert_eq "${expected}" "${OUT}"
  assert_eq "${expected}" "$(fingerprints)"
  stop_agents
}

key_rejects_unexpected() {
  local first
  new_gnupghome gnupg-source
  create_key one@example.com
  first="$(fingerprints)"
  GPG_PRIVATE_KEY="$(gpg --batch --armor --export-secret-keys)"
  export GPG_PRIVATE_KEY
  new_gnupghome gnupg-other
  run "${SETUP_KEY}" --expect 0000000000000000000000000000000000000000
  assert_fails
  assert_eq "" "${OUT}"
  assert_contains "${ERR}" "${first}"

  export GNUPGHOME="${T}/gnupg-source"
  create_key two@example.com
  GPG_PRIVATE_KEY="$(gpg --batch --armor --export-secret-keys)"
  new_gnupghome gnupg-both
  run "${SETUP_KEY}" --expect "${first}"
  assert_fails
  assert_eq "" "${OUT}"
  assert_contains "${ERR}" "expected one"
  stop_agents
}

key_requires_secret() {
  new_gnupghome gnupg-target
  run "${SETUP_KEY}" --expect 0000000000000000000000000000000000000000
  assert_fails
  assert_contains "${ERR}" GPG_PRIVATE_KEY
  GPG_PRIVATE_KEY="" run "${SETUP_KEY}" --expect 0000000000000000000000000000000000000000
  assert_fails
  assert_contains "${ERR}" GPG_PRIVATE_KEY
  assert_eq "" "$(fingerprints)"
  stop_agents
}

key_creates_temporary() {
  new_gnupghome gnupg-target
  run "${SETUP_KEY}" --temporary
  assert_succeeds
  assert_eq "$(fingerprints)" "${OUT}"
  assert_eq 40 "${#OUT}"
  # Fields 6 and 7: creation and expiry dates.
  assert_eq 86400 "$(gpg --batch --with-colons --list-secret-keys 2> /dev/null \
    | awk -F: '$1 == "sec" { print $7 - $6 }')"
  stop_agents
}

# ---------- release ----------

# Lay out build artifacts like actions/download-artifact does, one directory
# for each.
add_artifacts() {
  local item
  for item in \
    aur-snapcast-x86_64/snapcast-0.35.0-1.1-x86_64 \
    aur-snapcast-aarch64/snapcast-0.35.0-1.1-aarch64 \
    aur-python-snapcast-x86_64/python-snapcast-2.3.6-1.1-any; do
    mkdir -p "${T}/artifacts/${item%/*}"
    echo built > "${T}/artifacts/${item}.pkg.tar.zst"
  done
}

run_release() {
  GITHUB_SHA=3333333333333333333333333333333333333333 \
    run "${BUILD_REPO}" release --pins "${T}/pins.txt" --artifacts-dir "${T}/artifacts"
}

create_calls() { grep '^release create' "${FAKE_GH_DIR}/log" || true; }

release_publishes_all_files_once() {
  local call
  setup_gh; write_pins; add_artifacts
  run_release
  assert_succeeds
  assert_eq 2 "$(create_calls | wc -l)"

  call="$(create_calls | grep '^release create snapcast-0.35.0-1.1 ')"
  assert_contains "${call}" "${T}/artifacts/aur-snapcast-x86_64/snapcast-0.35.0-1.1-x86_64.pkg.tar.zst"
  assert_contains "${call}" "${T}/artifacts/aur-snapcast-aarch64/snapcast-0.35.0-1.1-aarch64.pkg.tar.zst"
  assert_contains "${call}" "--repo b0bbywan/odio-pacman-repo"
  assert_contains "${call}" "--target 3333333333333333333333333333333333333333"
  assert_contains "${call}" "--latest=false"
  assert_contains "${call}" "${SNAPCAST_COMMIT}"

  call="$(create_calls | grep '^release create python-snapcast-2.3.6-1.1 ')"
  assert_contains "${call}" "${T}/artifacts/aur-python-snapcast-x86_64/python-snapcast-2.3.6-1.1-any.pkg.tar.zst"
  assert_contains "${call}" "--latest=false"
  assert_contains "${call}" "${PYTHON_COMMIT}"
}

release_skips_published() {
  setup_gh; write_pins; add_artifacts; add_python_snapcast_release
  run_release
  assert_succeeds
  assert_eq 1 "$(create_calls | wc -l)"
  assert_contains "$(create_calls)" "release create snapcast-0.35.0-1.1 "
}

release_fails_if_file_missing() {
  setup_gh; write_pins; add_artifacts
  # The last package checked, so the others would already be published.
  rm "${T}/artifacts/aur-python-snapcast-x86_64/python-snapcast-2.3.6-1.1-any.pkg.tar.zst"
  run_release
  assert_fails
  assert_contains "${ERR}" python-snapcast-2.3.6-1.1-any.pkg.tar.zst
  assert_eq "" "$(create_calls)"
}

# The build of a package must not provide the file of another one.
release_only_uses_own_artifacts() {
  local file=snapcast-0.35.0-1.1-aarch64.pkg.tar.zst
  setup_gh; write_pins; add_artifacts
  mv "${T}/artifacts/aur-snapcast-aarch64/${file}" "${T}/artifacts/aur-python-snapcast-x86_64/"
  run_release
  assert_fails
  assert_contains "${ERR}" "${file}"
  assert_eq "" "$(create_calls)"
}

release_fails_on_api_error() {
  setup_gh; write_pins; add_artifacts
  export FAKE_GH_ERROR=1
  run_release
  assert_fails
  assert_contains "${ERR}" "HTTP 503"
  assert_eq "" "$(create_calls)"
}

# ---------- watch-aur.sh ----------

# Create a local AUR repository for a package, and print its HEAD.
add_aur_repository() {
  local dir="${T}/aur/$1.git"
  git init --quiet "${dir}"
  git -C "${dir}" -c user.name=test -c user.email=test@example.com \
    commit --quiet --allow-empty -m "$1"
  git -C "${dir}" rev-parse HEAD
}

# Pin both packages to their HEAD, unless a test changes it afterwards.
setup_watch() {
  setup_gh
  SNAPCAST_HEAD="$(add_aur_repository snapcast)"
  PYTHON_HEAD="$(add_aur_repository python-snapcast)"
  printf '%s\n' "snapcast ${SNAPCAST_HEAD} 0.35.0-1.1" \
    "python-snapcast ${PYTHON_HEAD} 2.3.6-1.1" > "${T}/pins.txt"
  export AUR_BASE_URL="file://${T}/aur"
}

run_watch() { run "${WATCH_AUR}" "${T}/pins.txt"; }

issue_calls() { grep '^issue create' "${FAKE_GH_DIR}/log" || true; }

watch_opens_one_issue() {
  local url state
  setup_watch
  sed -i "s/^snapcast .* /snapcast ${SNAPCAST_COMMIT} /" "${T}/pins.txt"
  run_watch
  assert_succeeds
  assert_eq 1 "$(issue_calls | wc -l)"
  assert_contains "$(issue_calls)" "--repo b0bbywan/odio-pacman-repo"
  assert_contains "$(issue_calls)" "--title AUR update: snapcast ${SNAPCAST_HEAD}"
  url="https://aur.archlinux.org/cgit/aur.git/diff/?h=snapcast&id=${SNAPCAST_HEAD}&id2=${SNAPCAST_COMMIT}"
  assert_contains "$(cat "${FAKE_GH_DIR}/log")" "${url}"

  for state in OPEN CLOSED; do
    : > "${FAKE_GH_DIR}/log"
    jq -n --arg title "AUR update: snapcast ${SNAPCAST_HEAD}" --arg state "${state}" \
      '[{title: $title, state: $state}]' > "${FAKE_GH_DIR}/issues.json"
    run_watch
    assert_succeeds
    assert_eq "" "$(issue_calls)"
  done

  # Another commit of the same package is another update.
  : > "${FAKE_GH_DIR}/log"
  jq -n --arg title "AUR update: snapcast ${PYTHON_COMMIT}" \
    '[{title: $title, state: "OPEN"}]' > "${FAKE_GH_DIR}/issues.json"
  run_watch
  assert_succeeds
  assert_eq 1 "$(issue_calls | wc -l)"
}

watch_ignores_current_pin() {
  setup_watch
  run_watch
  assert_succeeds
  assert_eq "" "$(issue_calls)"
}

watch_survives_unreachable_aur() {
  setup_watch
  sed -i "s/^python-snapcast .* /python-snapcast ${PYTHON_COMMIT} /" "${T}/pins.txt"
  mv "${T}/aur/snapcast.git" "${T}/aur/moved.git"
  run_watch
  assert_succeeds
  assert_contains "${OUT}" "::warning::"
  assert_contains "${OUT}" "snapcast"
  assert_eq 1 "$(issue_calls | wc -l)"
  assert_contains "$(issue_calls)" "AUR update: python-snapcast ${PYTHON_HEAD}"
}

# ---------- render-site.sh ----------

site_has_pages() {
  local text
  mkdir -p "${T}/site"
  echo key > "${T}/site/key.gpg"
  run "${RENDER_SITE}" "${T}/site"
  assert_succeeds
  # Without the tags that pandoc adds to highlight code.
  text="$(sed 's/<[^>]*>//g' "${T}/site/index.html")"
  assert_contains "${text}" ED247AB368133B5802AF85FBB746A87BDD1FFD2F
  assert_contains "${text}" "SigLevel = Required DatabaseOptional"
  # shellcheck disable=SC2016
  assert_contains "${text}" 'Server = https://pacman.odio.love/$arch'
  assert_contains "$(cat "${T}/site/sitemap.xml")" "https://pacman.odio.love/"
  # The site only has this page: a link to another file here would be broken.
  assert_eq "" "$(grep -oE 'href="[^"]*"' "${T}/site/index.html" | grep -vE '"(https://|#)' || true)"
  # Nothing else: Pages ignores a CNAME file when Actions deploys the site.
  assert_eq "index.html
key.gpg
robots.txt
sitemap.xml" "$(list_dir "${T}/site")"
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
  download_refuses_to_clean_its_repository \
  key_accepts_expected \
  key_rejects_unexpected \
  key_requires_secret \
  key_creates_temporary \
  release_publishes_all_files_once \
  release_skips_published \
  release_fails_if_file_missing \
  release_only_uses_own_artifacts \
  release_fails_on_api_error \
  watch_opens_one_issue \
  watch_ignores_current_pin \
  watch_survives_unreachable_aur \
  site_has_pages
