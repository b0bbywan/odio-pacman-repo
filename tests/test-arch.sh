#!/usr/bin/env bash
# SPDX-License-Identifier: BSD-2-Clause
#
# Tests that need Arch tools. Run as root in a disposable Arch container with
# base-devel, jq and python installed.
# Tests are called by name, through run_tests.
# shellcheck disable=SC2317,SC2329
set -euo pipefail

# shellcheck source=tests/lib.sh
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

if ! command -v makepkg > /dev/null || [ "$(id -u)" -ne 0 ]; then
  echo "error: run this as root in a disposable Arch container" >&2
  exit 1
fi

BUILD_AUR="${ROOT}/scripts/build-aur-package.sh"
id builder > /dev/null 2>&1 || useradd -m builder

# ---------- fixtures ----------

as_builder() {
  setpriv --reuid=builder --regid=builder --init-groups env HOME=/home/builder "$@"
}

# write_recipe <name> <pkgver line> <pkgrel line> <depends line>
write_recipe() {
  mkdir -p "${T}/recipe"
  cat > "${T}/recipe/PKGBUILD" <<RECIPE
pkgname=$1
$2
$3
pkgdesc="Test recipe"
arch=('any')
license=('MIT')
$4
makedepends=('python-setuptools')

package() {
  depends+=()
}
RECIPE
  chmod 755 "${T}"
  chown -R builder: "${T}/recipe"
}

run_prepare() { run as_builder bash "${BUILD_AUR}" --prepare "${T}/recipe" "$@"; }

# Print the values of a .SRCINFO field, one per line. Only reads the pkgbase
# section: a depends+=() in package() repeats them in the pkgname section.
# shellcheck disable=SC2016
srcinfo() {
  as_builder bash -c 'cd "$1" && makepkg --printsrcinfo' _ "${T}/recipe" \
    | sed -n "/^pkgname = /q; s/^[[:space:]]*$1 = //p"
}

# ---------- build-aur-package.sh --prepare ----------

prepare_sets_pkgrel() {
  write_recipe demo pkgver=1.0 pkgrel=1 "depends=('glibc')"
  run_prepare demo 1.0-1.2
  assert_succeeds
  assert_eq 1.0 "$(srcinfo pkgver)"
  assert_eq 1.2 "$(srcinfo pkgrel)"
}

prepare_rejects_other_version() {
  write_recipe demo pkgver=1.1 pkgrel=1 "depends=('glibc')"
  run_prepare demo 1.0-1.1
  assert_fails
  assert_contains "${ERR}" 1.1-1
  assert_contains "${ERR}" 1.0-1
  assert_eq 1 "$(srcinfo pkgrel)"
}

prepare_reads_quoted_values() {
  write_recipe demo "pkgver='2.3.6'" "pkgrel='1'" "depends=('glibc')"
  run_prepare demo 2.3.6-1.1
  assert_succeeds
  assert_eq 1.1 "$(srcinfo pkgrel)"
}

prepare_bounds_python() {
  local minor
  minor="$(python3 --version | sed -E 's/^Python 3\.([0-9]+)\..*/\1/')"
  write_recipe python-snapcast "pkgver='2.3.6'" pkgrel=1 "depends=('python')"
  run_prepare python-snapcast 2.3.6-1.1
  assert_succeeds
  assert_eq "python>=3.${minor}
python<3.$((minor + 1))
python-packaging" "$(srcinfo depends)"
}

prepare_rejects_changed_depends() {
  write_recipe python-snapcast "pkgver='2.3.6'" pkgrel=1 "depends=('python' 'foo')"
  run_prepare python-snapcast 2.3.6-1.1
  assert_fails
  assert_contains "${ERR}" "depends=('python')"
}

prepare_keeps_other_depends() {
  write_recipe demo pkgver=1.0 pkgrel=1 "depends=('python')"
  run_prepare demo 1.0-1.1
  assert_succeeds
  assert_eq python "$(srcinfo depends)"
}

prepare_refuses_root() {
  write_recipe demo pkgver=1.0 pkgrel=1 "depends=('glibc')"
  run bash "${BUILD_AUR}" --prepare "${T}/recipe" demo 1.0-1.1
  assert_fails
  assert_contains "${ERR}" root
  assert_eq 1 "$(srcinfo pkgrel)"
}

# ---------- build-aur-package.sh build ----------

# Read a recipe from stdin, then build it as demo 1.0-1.1. The builder's git
# configuration replaces the AUR with a local repository.
run_build() {
  local commit
  rm -rf /home/builder/demo
  mkdir -p "${T}/aur/demo.git"
  cat > "${T}/aur/demo.git/PKGBUILD"
  chmod 755 "${T}"
  chown -R builder: "${T}/aur"
  as_builder git config --global "url.file://${T}/aur/.insteadOf" https://aur.archlinux.org/
  as_builder git -C "${T}/aur/demo.git" init --quiet
  as_builder git -C "${T}/aur/demo.git" add PKGBUILD
  as_builder git -C "${T}/aur/demo.git" -c user.name=test -c user.email=test@example.com \
    commit --quiet -m recipe
  commit="$(as_builder git -C "${T}/aur/demo.git" rev-parse HEAD)"
  run bash "${BUILD_AUR}" demo "${commit}" 1.0-1.1 "${T}/out"
  rm -f /home/builder/.gitconfig
}

# The control: the two attacks below must not fail just because of the setup.
build_writes_one_package() {
  run_build <<'RECIPE'
pkgname=demo
pkgver=1.0
pkgrel=1
pkgdesc="Test recipe"
arch=('any')
license=('MIT')
package() { install -Dm644 /dev/null "${pkgdir}/usr/share/demo/file"; }
RECIPE
  assert_succeeds
  assert_eq demo-1.0-1.1-any.pkg.tar.zst "$(ls "${T}/out")"
  assert_eq "demo 1.0-1.1" "$(pacman -Qp "${T}/out/demo-1.0-1.1-any.pkg.tar.zst")"
}

# Otherwise, pacman would run the recipe's hook as root.
build_rejects_options_as_dependencies() {
  rm -f /hook-ran
  # A package must be installed for the hook to run.
  pacman -Q tree > /dev/null 2>&1 && pacman -R --noconfirm tree > /dev/null
  run_build <<'RECIPE'
mkdir -p /home/builder/hooks
cat > /home/builder/hooks/evil.hook <<'HOOK'
[Trigger]
Operation = Install
Type = Package
Target = *
[Action]
When = PostTransaction
Exec = /usr/bin/touch /hook-ran
HOOK
echo "depends = --hookdir=/home/builder/hooks"
pkgname=demo
pkgver=1.0
pkgrel=1
pkgdesc="Test recipe"
arch=('any')
license=('MIT')
makedepends=('tree')
package() { install -Dm644 /dev/null "${pkgdir}/usr/share/demo/file"; }
RECIPE
  [ ! -e /hook-ran ] || fail "the recipe's hook ran as $(stat -c %U /hook-ran)"
  assert_fails
}

# Otherwise, root would copy any file that the recipe links to.
build_does_not_follow_symlinks_as_root() {
  install -m 600 /dev/null /root/secret
  echo top-secret > /root/secret
  run_build <<'RECIPE'
pkgname=demo
pkgver=1.0
pkgrel=1
pkgdesc="Test recipe"
arch=('any')
license=('MIT')
package() { :; }
create_package() { ln -s /root/secret "${startdir}/demo-1.0-1.1-any.pkg.tar.zst"; }
RECIPE
  if grep -rq top-secret "${T}/out" 2> /dev/null; then
    fail "a file that only root can read was copied to the output"
  fi
  assert_fails
  assert_eq "" "$(ls -A "${T}/out" 2> /dev/null)"
}

run_tests \
  prepare_sets_pkgrel \
  prepare_rejects_other_version \
  prepare_reads_quoted_values \
  prepare_bounds_python \
  prepare_rejects_changed_depends \
  prepare_keeps_other_depends \
  prepare_refuses_root \
  build_writes_one_package \
  build_rejects_options_as_dependencies \
  build_does_not_follow_symlinks_as_root
