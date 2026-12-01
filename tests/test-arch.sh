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
BUILD_REPO="${ROOT}/scripts/build-pacman-repo.sh"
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

# ---------- build-pacman-repo.sh build ----------

# make_package <file> <name> <version> <arch>
make_package() {
  local dir="${T}/package"
  rm -rf "${dir}"
  mkdir -p "${dir}/usr/share/$2"
  touch "${dir}/usr/share/$2/file"
  cat > "${dir}/.PKGINFO" <<INFO
pkgname = $2
pkgbase = $2
pkgver = $3
pkgdesc = Test package
url = https://example.com
builddate = 1700000000
packager = Test
size = 0
arch = $4
license = MIT
INFO
  tar --zstd -cf "$1" -C "${dir}" .PKGINFO usr
}

# Create the 15 packages that download provides, and a signing key.
setup_repo() {
  local name arch
  mkdir -p "${T}/pkgs"
  for name in odio-api odioctl mpd-discplayer qbzd odio-kiosk snapcast; do
    for arch in x86_64 aarch64; do
      make_package "${T}/pkgs/${name}-1.0-1-${arch}.pkg.tar.zst" "${name}" 1.0-1 "${arch}"
    done
  done
  for name in snapclientmpris mpd2mpris python-snapcast; do
    make_package "${T}/pkgs/${name}-1.0-1-any.pkg.tar.zst" "${name}" 1.0-1 any
  done
  export GNUPGHOME="${T}/gnupg"
  mkdir -m 700 "${GNUPGHOME}"
  KEY="$("${ROOT}/scripts/setup-signing-key.sh" --temporary 2> /dev/null)"
}

run_build_repo() {
  run "${BUILD_REPO}" build --gpg-key-id "${KEY}" --pkgs-dir "${T}/pkgs" --site-dir "${T}/site"
}

build_creates_site() {
  local arch file
  setup_repo
  run_build_repo
  assert_succeeds
  for arch in x86_64 aarch64; do
    assert_eq 9 "$(find "${T}/site/${arch}" -name '*.pkg.tar.zst' | wc -l)"
    assert_eq 9 "$(find "${T}/site/${arch}" -name '*.pkg.tar.zst.sig' | wc -l)"
    # Only packages for this architecture, or for any.
    assert_eq 0 "$(find "${T}/site/${arch}" -name '*.pkg.tar.zst' \
      ! -name "*-${arch}.*" ! -name '*-any.*' | wc -l)"
    for file in "${arch}/odio.db" "${arch}/odio.files" key.gpg; do
      [ -s "${T}/site/${file}" ] || fail "missing or empty: ${file}"
    done
  done
  assert_eq "" "$(find "${T}/site" -type l)"
  assert_eq "" "$(find "${T}/site" -name 'odio.*.sig')"
}

build_databases_are_complete() {
  local arch
  setup_repo
  run_build_repo
  assert_succeeds
  for arch in x86_64 aarch64; do
    assert_eq "mpd-discplayer
mpd2mpris
odio-api
odio-kiosk
odioctl
python-snapcast
qbzd
snapcast
snapclientmpris" "$(bsdtar -xOf "${T}/site/${arch}/odio.db" '*/desc' \
      | awk '/^%NAME%$/ { getline; print }' | LC_ALL=C sort)"
  done
}

build_signatures_verify() {
  local sig count=0
  setup_repo
  run_build_repo
  assert_succeeds
  export GNUPGHOME="${T}/gnupg-client"
  mkdir -m 700 "${GNUPGHOME}"
  gpg --batch --quiet --import "${T}/site/key.gpg"
  assert_eq "" "$(gpg --batch --with-colons --list-secret-keys)"
  while IFS= read -r sig; do
    gpg --batch --quiet --verify "${sig}" "${sig%.sig}" 2> /dev/null \
      || fail "bad signature: ${sig}"
    count=$((count + 1))
  done < <(find "${T}/site" -name '*.sig')
  assert_eq 18 "${count}"
}

build_rejects_missing_package() {
  setup_repo
  rm "${T}/pkgs/odioctl-1.0-1-aarch64.pkg.tar.zst"
  run_build_repo
  assert_fails
  assert_contains "${ERR}" odioctl
}

# A file must not bring in another package, version or architecture.
build_rejects_mislabeled_packages() {
  local file=snapcast-1.0-1-x86_64.pkg.tar.zst
  setup_repo
  make_package "${T}/pkgs/${file}" glibc 1.0-1 x86_64
  run_build_repo
  assert_fails
  assert_contains "${ERR}" "${file}"
  make_package "${T}/pkgs/${file}" snapcast 9.9-1 x86_64
  run_build_repo
  assert_fails
  assert_contains "${ERR}" "${file}"
  make_package "${T}/pkgs/${file}" snapcast 1.0-1 aarch64
  run_build_repo
  assert_fails
  assert_contains "${ERR}" "${file}"
}

build_starts_clean() {
  setup_repo
  mkdir -p "${T}/site/x86_64"
  make_package "${T}/site/x86_64/odioctl-0.9-1-x86_64.pkg.tar.zst" odioctl 0.9-1 x86_64
  run_build_repo
  assert_succeeds
  [ ! -e "${T}/site/x86_64/odioctl-0.9-1-x86_64.pkg.tar.zst" ] || fail "the old package is still there"
}

# build deletes its output directory first.
build_refuses_to_delete_packages() {
  setup_repo
  run "${BUILD_REPO}" build --gpg-key-id "${KEY}" --pkgs-dir "${T}/pkgs" --site-dir "${T}"
  assert_fails
  assert_contains "${ERR}" "contains the packages"
  assert_eq 15 "$(find "${T}/pkgs" -name '*.pkg.tar.zst' | wc -l)"
}

# ---------- smoke-test.sh ----------

load_smoke_test() {
  # shellcheck source=scripts/smoke-test.sh
  source "${ROOT}/scripts/smoke-test.sh"
}

# compile_library <C code>
compile_library() {
  mkdir -p "${T}/root/usr/lib/demo"
  gcc -shared -fPIC -Wl,-soname,libdemo.so.1 -x c - \
    -o "${T}/root/usr/lib/demo/libdemo.so.1" <<< "$1"
}

# A program that uses a library, and a static one.
compile_demo() {
  mkdir -p "${T}/root/usr/bin"
  compile_library 'int demo_value(void) { return 42; }'
  gcc -x c - -x none "${T}/root/usr/lib/demo/libdemo.so.1" -Wl,-rpath,/usr/lib/demo \
    -o "${T}/root/usr/bin/demo" \
    <<< 'int demo_value(void); int main(void) { return demo_value() != 42; }'
  gcc -static -x c - -o "${T}/root/usr/bin/demo-static" <<< 'int main(void) { return 0; }'
}

# Install the files in ${T}/root as a package named demo.
install_demo() {
  cat > "${T}/root/.PKGINFO" <<'INFO'
pkgname = demo
pkgbase = demo
pkgver = 1.0-1
pkgdesc = Test package
url = https://example.com
builddate = 1700000000
packager = Test
size = 0
arch = any
INFO
  tar --zstd -cf "${T}/demo-1.0-1-any.pkg.tar.zst" -C "${T}/root" .PKGINFO usr
  pacman -U --noconfirm "${T}/demo-1.0-1-any.pkg.tar.zst" > /dev/null 2>&1
}

# The control: none of the cases below may fail just because of the setup.
smoke_accepts_working_binaries() {
  load_smoke_test; compile_demo; install_demo
  /usr/bin/demo
  /usr/bin/demo-static
  check_libraries demo
  assert_eq "" "${REASONS[*]}"
}

smoke_detects_missing_library() {
  load_smoke_test; compile_demo
  rm "${T}/root/usr/lib/demo/libdemo.so.1"
  install_demo
  check_libraries demo
  assert_contains "${REASONS[*]}" "/usr/bin/demo: "
  assert_contains "${REASONS[*]}" "libdemo.so.1"
}

smoke_detects_missing_symbol() {
  load_smoke_test; compile_demo
  compile_library 'int other_value(void) { return 42; }'
  install_demo
  check_libraries demo
  assert_contains "${REASONS[*]}" "/usr/bin/demo: "
  assert_contains "${REASONS[*]}" "demo_value"
}

smoke_detects_damaged_library() {
  load_smoke_test; compile_demo
  : > "${T}/root/usr/lib/demo/libdemo.so.1"
  install_demo
  check_libraries demo
  assert_contains "${REASONS[*]}" "/usr/bin/demo: "
  assert_contains "${REASONS[*]}" "libdemo.so.1"
}

smoke_detects_other_architecture() {
  load_smoke_test; compile_demo
  # e_machine, at offset 18 of the ELF header: aarch64.
  printf '\xb7\x00' | dd of="${T}/root/usr/bin/demo-static" bs=1 seek=18 conv=notrunc status=none
  install_demo
  check_libraries demo
  assert_contains "${REASONS[*]}" "/usr/bin/demo-static: "
}

# The service starts with snapclientmpris.cli, the only module using zeroconf.
smoke_imports_the_service_entry_point() {
  local dir
  load_smoke_test
  dir="$(python3 -c 'import sysconfig; print(sysconfig.get_path("purelib"))')/snapclientmpris"
  mkdir -p "${dir}"
  touch "${dir}/__init__.py" "${dir}/snapclientmpris.py" "${dir}/mpris.py"
  echo "import missing_dependency" > "${dir}/cli.py"
  check_modules snapclientmpris
  rm -r "${dir}"
  assert_contains "${REASONS[*]}" "missing_dependency"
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
  build_does_not_follow_symlinks_as_root \
  build_creates_site \
  build_databases_are_complete \
  build_signatures_verify \
  build_rejects_missing_package \
  build_rejects_mislabeled_packages \
  build_starts_clean \
  build_refuses_to_delete_packages \
  smoke_accepts_working_binaries \
  smoke_detects_missing_library \
  smoke_detects_missing_symbol \
  smoke_detects_damaged_library \
  smoke_detects_other_architecture \
  smoke_imports_the_service_entry_point
