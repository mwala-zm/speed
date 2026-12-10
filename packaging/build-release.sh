#!/bin/sh
# Builds everything that goes into a release:
#
#   dist/release/     binaries (.tar.gz, .zip), Linux packages (.deb, .rpm,
#                     .apk) and checksums.txt, to attach to the GitHub release
#   dist/manifests/   AUR, Chocolatey and winget manifests with the version
#                     and checksums filled in, ready to submit
#
# Needs zig, tar, zip and nfpm (https://nfpm.goreleaser.com) on the PATH.
#
#   packaging/build-release.sh
#
# Set SPEEDY_BASE_URL to make the manifests download from somewhere other
# than the GitHub release (used to test them before publishing).
set -eu

cd "$(dirname "$0")/.."

version=$(sed -n 's/.*\.version = "\(.*\)".*/\1/p' build.zig.zon)
license=$(cat packaging/license-id)
base_url="${SPEEDY_BASE_URL:-https://github.com/mwala-zm/speed/releases/download/v$version}"

dist=dist
release="$dist/release"
manifests="$dist/manifests"
work="$dist/work"
rm -rf "$dist"
mkdir -p "$release" "$manifests" "$work"

sha256() {
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "$1" | cut -d ' ' -f 1
  else
    shasum -a 256 "$1" | cut -d ' ' -f 1
  fi
}

echo "==> Building speedy $version"

# Each line: <zig target> <asset name> <nfpm architecture, or - for none>.
while read -r target name nfpm_arch; do
  echo "--> $target"
  zig build -Dtarget="$target" -Doptimize=ReleaseSafe --prefix "$work/$target"

  case "$target" in
    *windows*)
      (cd "$work/$target/bin" && zip -q "$OLDPWD/$release/$name.zip" speedy.exe)
      ;;
    *)
      tar -czf "$release/$name.tar.gz" -C "$work/$target/bin" speedy
      ;;
  esac

  if [ "$nfpm_arch" != "-" ]; then
    sed -e "s|@NFPM_ARCH@|$nfpm_arch|" \
      -e "s|@VERSION@|$version|" \
      -e "s|@LICENSE@|$license|" \
      -e "s|@BINARY@|$work/$target/bin/speedy|" \
      packaging/nfpm.yaml > "$work/nfpm-$nfpm_arch.yaml"
    for packager in deb rpm apk; do
      nfpm package --config "$work/nfpm-$nfpm_arch.yaml" --packager "$packager" --target "$release/" >/dev/null
    done
  fi
done <<TARGETS
x86_64-linux-musl speedy-linux-x86_64 amd64
aarch64-linux-musl speedy-linux-aarch64 arm64
x86_64-macos speedy-darwin-x86_64 -
aarch64-macos speedy-darwin-arm64 -
x86_64-windows speedy-windows-x86_64 -
TARGETS

echo "==> Writing checksums"
(
  cd "$release"
  for file in *; do
    printf '%s  %s\n' "$(sha256 "$file")" "$file"
  done > ../checksums.txt
  mv ../checksums.txt checksums.txt
)

sha_linux_x86_64=$(sha256 "$release/speedy-linux-x86_64.tar.gz")
sha_linux_aarch64=$(sha256 "$release/speedy-linux-aarch64.tar.gz")
sha_windows_x86_64=$(sha256 "$release/speedy-windows-x86_64.zip")
sha_windows_x86_64_upper=$(printf '%s' "$sha_windows_x86_64" | tr 'a-f' 'A-F')

# Copies a template to its destination with the placeholders filled in.
render() {
  mkdir -p "$(dirname "$2")"
  sed -e "s|@VERSION@|$version|g" \
    -e "s|@LICENSE@|$license|g" \
    -e "s|@BASE_URL@|$base_url|g" \
    -e "s|@SHA256_LINUX_X86_64@|$sha_linux_x86_64|g" \
    -e "s|@SHA256_LINUX_AARCH64@|$sha_linux_aarch64|g" \
    -e "s|@SHA256_WINDOWS_X86_64@|$sha_windows_x86_64|g" \
    -e "s|@SHA256_WINDOWS_X86_64_UPPER@|$sha_windows_x86_64_upper|g" \
    "$1" > "$2"
}

echo "==> Writing manifests"
render packaging/aur/speedy-git/PKGBUILD "$manifests/aur/speedy-git/PKGBUILD"
render packaging/aur/speedy-bin/PKGBUILD "$manifests/aur/speedy-bin/PKGBUILD"
render packaging/chocolatey/speedy.nuspec "$manifests/chocolatey/speedy.nuspec"
render packaging/chocolatey/tools/chocolateyinstall.ps1 "$manifests/chocolatey/tools/chocolateyinstall.ps1"
winget_dir="$manifests/winget/manifests/m/MwalaMulenga/Speedy/$version"
for file in packaging/winget/*.yaml; do
  render "$file" "$winget_dir/$(basename "$file")"
done

rm -rf "$work"
echo "==> Done"
ls -1 "$release"
