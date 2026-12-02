<p align="center">
  <a href="https://odio.love"><img src="https://odio.love/logo.png" alt="odio" width="160" /></a>
</p>
<h1 align="center">odio-pacman-repo</h1>
<p align="center"><em>Automated pacman repository for the odio ecosystem.</em></p>
<p align="center">
  <a href="https://github.com/b0bbywan/odio-pacman-repo/actions/workflows/update-repo.yml"><img src="https://github.com/b0bbywan/odio-pacman-repo/actions/workflows/update-repo.yml/badge.svg" alt="Update pacman repository" /></a>
  <a href="https://github.com/sponsors/b0bbywan"><img src="https://img.shields.io/github/sponsors/b0bbywan?label=Sponsor&logo=GitHub" alt="GitHub Sponsors" /></a>
</p>
<p align="center">
  <a href="https://pacman.odio.love"><img src="https://img.shields.io/badge/Live%20repo-5ab81e" alt="Live at pacman.odio.love" /></a>
  <a href="#install"><img src="https://img.shields.io/badge/Install%20guide-0082FC" alt="Install guide" /></a>
</p>
<p align="center">
  Part of the <a href="https://odio.love">odio</a> project, see the <a href="https://docs.odio.love/">full documentation</a>.
</p>
<p align="center">
  <a href="https://archlinux.org/"><img src="https://img.shields.io/badge/Arch%20Linux-1793D1?logo=archlinux&logoColor=white" alt="Arch Linux" /></a>
  <a href="https://pages.github.com/"><img src="https://img.shields.io/badge/GitHub%20Pages-181717?logo=githubpages&logoColor=white" alt="GitHub Pages" /></a>
  <a href="https://github.com/features/actions"><img src="https://img.shields.io/badge/GitHub%20Actions-2088FF?logo=githubactions&logoColor=white" alt="GitHub Actions" /></a>
  <a href="https://www.gnu.org/software/bash/"><img src="https://img.shields.io/badge/GNU%20Bash-4EAA25?logo=gnubash&logoColor=white" alt="GNU Bash" /></a>
</p>

# Odio Pacman Repository

Signed pacman repository for the [odio](https://odio.love) ecosystem, for Arch
Linux and Arch Linux ARM (`x86_64` and `aarch64`), served via GitHub Pages. It
only has final releases. For Debian, see
[odio-apt-repo](https://github.com/b0bbywan/odio-apt-repo).

## Packages

| Package | Source |
|---------|--------|
| `odio-api` | [b0bbywan/go-odio-api](https://github.com/b0bbywan/go-odio-api) |
| `odioctl` | [b0bbywan/odioctl](https://github.com/b0bbywan/odioctl) |
| `mpd-discplayer` | [b0bbywan/go-mpd-discplayer](https://github.com/b0bbywan/go-mpd-discplayer) |
| `qbzd` | [b0bbywan/odio-qbz](https://github.com/b0bbywan/odio-qbz), pinned at `v2.1.2` |
| `odio-kiosk` | [b0bbywan/odio-framebuffer-ui](https://github.com/b0bbywan/odio-framebuffer-ui) |
| `snapclientmpris` | [b0bbywan/snapclientmpris](https://github.com/b0bbywan/snapclientmpris) |
| `mpd2mpris` | [b0bbywan/mpd2mpris](https://github.com/b0bbywan/mpd2mpris) |
| `snapcast` | [AUR](https://aur.archlinux.org/packages/snapcast), built here |
| `python-snapcast` | [AUR](https://aur.archlinux.org/packages/python-snapcast), built here |

`snapclientmpris` needs both AUR packages. Thanks to their maintainers, Bart De
Vries (`snapcast`) and Francesco (`python-snapcast`). Their recipes are used at
reviewed commits with three changes: the rebuild number in `pkgrel`, no debug
package, and for `python-snapcast`, the supported Python version and its missing
`python-packaging` dependency.

## Install

Import the signing key, after checking that its fingerprint is
`ED247AB368133B5802AF85FBB746A87BDD1FFD2F`:

```bash
curl -fsSLO https://pacman.odio.love/key.gpg
gpg --show-keys key.gpg   # check the fingerprint
sudo pacman-key --add key.gpg
sudo pacman-key --lsign-key ED247AB368133B5802AF85FBB746A87BDD1FFD2F
```

Add the repository:

```ini
# At the end of /etc/pacman.conf: official repositories keep priority.
[odio]
SigLevel = Required DatabaseOptional
Server = https://pacman.odio.love/$arch
```

Then install packages, for example:

```bash
sudo pacman -Syu odio-api
```

Always use `-Syu`, not `-Sy`: Arch does not support partial upgrades. Only the
latest version of each package is available.

As in the official repositories, packages are signed but databases are not. The
key expires on 2028-11-30. Before then, its extended version will have to be
imported in the same way, or installed from a keyring package.

## How it works

1. An odio package publishes a GitHub release with its `.pkg.tar.zst` files,
   and notifies `odio-apt-repo`.
2. `odio-apt-repo` triggers `update-repo.yml` here. Its scheduled runs on Monday
   and Thursday do too.
3. Pinned AUR versions that have no release yet are built in containers without
   secrets, then published as releases of this repository.
4. Packages are downloaded, or restored from a cache. Each one is checked
   against the SHA-256 digest of its release asset, then checked again in a
   separate job, which signs it and builds the databases.
5. GitHub Pages serves the result. At the same time, a smoke test installs and
   checks every package on both architectures. It does not block publishing, but
   the run fails if a package is broken.

Pull requests run the same steps with a temporary key, and publish nothing.

## Maintenance

### Update an AUR package

`watch-aur.sh` opens an issue when a recipe changes.

1. Review the changes linked in the issue, including any install script: it
   runs as root on users' machines.
2. In a pull request, update the commit and the version in `aur/pins.txt`. The
   version is `<pkgver>-<AUR pkgrel>.<rebuild>`, for example `0.35.0-1.1`. If
   the recipe's version did not change, bump `<rebuild>`.

### Rebuild a package

When the smoke test reports that a package is broken, for example after a
library or Python update:

- `snapcast`, `python-snapcast`: bump `<rebuild>` in `aur/pins.txt`.
- `odio-kiosk`: bump `pkgrel` and attach the new packages to its existing
  release, as its README describes. Then publish by hand.
- `qbzd`: it is not rebuilt. If it can no longer be installed, remove it from
  the list in `scripts/build-pacman-repo.sh`, from the fixtures in
  `tests/test-host.sh` and `tests/test-arch.sh`, and from the table above. Also
  update the number of packages in `scripts/smoke-test.sh` and in both test
  files.
- Other packages: publish a patch release.

### Publish by hand

```bash
gh workflow run update-repo.yml -R b0bbywan/odio-pacman-repo
```

If only the `deploy` job failed, re-run the failed jobs. If `aur-release`
failed, start a new run instead, which skips the releases that are already
published. A re-run uses its original commit, which GitHub can refuse to tag
once `main` has moved. If it left a draft release behind, delete it by hand.

### Secrets

| Secret | Where | Description |
|--------|-------|-------------|
| `GPG_PRIVATE_KEY` | `odio-pacman-repo` | Signing key, without a passphrase. It is not the apt key |
| `PACMAN_REPO_TOKEN` | `odio-apt-repo` | Fine-grained token limited to `odio-pacman-repo`, with `Actions: write` |

### Scripts and tests

```bash
scripts/build-pacman-repo.sh --help
bash tests/test-host.sh
docker run --rm -v "$PWD":/repo:ro archlinux:latest bash -c \
  'pacman -Syu --noconfirm --needed base-devel git jq python && cp -r /repo /work && bash /work/tests/test-arch.sh'
```

## License

BSD 2-Clause, see [LICENSE](https://github.com/b0bbywan/odio-pacman-repo/blob/main/LICENSE). Each package has its own license.
