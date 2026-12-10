# Packaging

Everything needed to publish `speedy` to package managers.

Pushing a `v*` tag runs the release workflow, which calls
`build-release.sh`. That script builds the binaries and the Linux packages,
and writes the AUR, Chocolatey and winget manifests with the version and
checksums filled in. The manifests are attached to the GitHub release as
`speedy-package-manifests.tar.gz`.

The GitHub release is published automatically. The package registries are
not: each one needs your own account, so submitting to them is a manual step,
described below.

| Path | For |
| --- | --- |
| `build-release.sh` | Builds every release artifact into `dist/` |
| `license-id` | The license identifier written into every manifest |
| `nfpm.yaml` | `.deb`, `.rpm` and `.apk` packages |
| `aur/speedy-bin/` | AUR package that installs the prebuilt binary |
| `aur/speedy-git/` | AUR package that builds the latest commit |
| `chocolatey/` | Chocolatey package |
| `winget/` | winget manifests |
| `../Formula/speedy.rb` | Homebrew formula |
| `../flake.nix` | Nix flake |

## Before the first release

Set the project's license. Add a `LICENSE` file to the repository and put its
[SPDX identifier](https://spdx.org/licenses/) (for example `MIT`) in
`license-id`. The registries below reject packages without one.

## Publishing

Unpack `speedy-package-manifests.tar.gz` from the release, then:

### AUR

Needs an [AUR account](https://aur.archlinux.org/register) with an SSH key.
For each of `speedy-bin` and `speedy-git`:

```shell
git clone ssh://aur@aur.archlinux.org/speedy-bin.git
cp manifests/aur/speedy-bin/PKGBUILD speedy-bin/
cd speedy-bin
makepkg --printsrcinfo > .SRCINFO
git add PKGBUILD .SRCINFO
git commit -m "Update to the latest release"
git push
```

`speedy-git` follows the main branch, so it only needs publishing once.

### Chocolatey

Needs a [Chocolatey account](https://community.chocolatey.org/account/Register)
and its API key. The release includes the built `speedy.<version>.nupkg`:

```powershell
choco push speedy.<version>.nupkg --source https://push.chocolatey.org/ --api-key <key>
```

New packages wait for moderator review before they appear.

### winget

Copy `manifests/winget/manifests/m/MwalaMulenga` into the same path of a fork
of [microsoft/winget-pkgs](https://github.com/microsoft/winget-pkgs) and open
a pull request. On Windows, check the manifests first:

```powershell
winget validate --manifest manifests\winget\manifests\m\MwalaMulenga\Speedy\<version>
```

### Linux packages

The `.deb`, `.rpm` and `.apk` files are attached to the GitHub release and
need nothing further. They are not in any distribution's own repository.

### Homebrew and Nix

Both build from this repository, so there is nothing to submit.
