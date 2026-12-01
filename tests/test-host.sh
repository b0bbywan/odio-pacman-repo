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

# add_release <repo> <latest|tags/TAG> <tag> <asset>...
add_release() {
  local path="${FAKE_GH_DIR}/api/repos/b0bbywan/$1/releases/$2.json" tag="$3"
  shift 3
  mkdir -p "$(dirname "${path}")"
  jq -n --arg tag "${tag}" '{
    tag_name: $tag, draft: false, prerelease: false,
    assets: [$ARGS.positional[] | {
      name: ., state: "uploaded", digest: ("sha256:" + ("0" * 64)),
      url: ("https://api.github.com/assets/" + .)
    }]
  }' --args "$@" > "${path}"
}

add_snapcast_release() {
  add_release odio-pacman-repo tags/snapcast-0.35.0-1.1 snapcast-0.35.0-1.1 "$@"
}

add_python_snapcast_release() {
  add_release odio-pacman-repo tags/python-snapcast-2.3.6-1.1 python-snapcast-2.3.6-1.1 \
    python-snapcast-2.3.6-1.1-any.pkg.tar.zst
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

run_tests \
  plan_lists_missing_versions \
  plan_skips_published_versions \
  plan_rejects_incomplete_release \
  plan_fails_on_api_error \
  plan_rejects_bad_pins
