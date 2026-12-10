#!/bin/sh
# Installs the latest released `speedy` binary.
#
#   curl -fsSL https://raw.githubusercontent.com/mwala-zm/speed/main/install.sh | sh
#
# Set SPEEDY_INSTALL_DIR to choose where it goes (default: ~/.local/bin).
set -eu

repo="mwala-zm/speed"
dir="${SPEEDY_INSTALL_DIR:-$HOME/.local/bin}"

os=$(uname -s)
arch=$(uname -m)
case "$os" in
  Darwin) os=darwin ;;
  Linux) os=linux ;;
  *) echo "speedy: unsupported operating system: $os" >&2; exit 1 ;;
esac
case "$os-$arch" in
  darwin-arm64 | darwin-x86_64 | linux-x86_64 | linux-aarch64) ;;
  linux-arm64) arch=aarch64 ;;
  *) echo "speedy: unsupported architecture: $arch" >&2; exit 1 ;;
esac

asset="speedy-$os-$arch.tar.gz"
base="https://github.com/$repo/releases/latest/download"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

echo "Downloading $asset..."
curl -fsSL "$base/$asset" -o "$tmp/$asset"
curl -fsSL "$base/checksums.txt" -o "$tmp/checksums.txt"

expected=$(grep " $asset\$" "$tmp/checksums.txt" | cut -d ' ' -f 1)
if command -v sha256sum >/dev/null 2>&1; then
  actual=$(sha256sum "$tmp/$asset" | cut -d ' ' -f 1)
else
  actual=$(shasum -a 256 "$tmp/$asset" | cut -d ' ' -f 1)
fi
if [ -z "$expected" ] || [ "$expected" != "$actual" ]; then
  echo "speedy: checksum mismatch for $asset" >&2
  exit 1
fi

tar -xzf "$tmp/$asset" -C "$tmp"
mkdir -p "$dir"
install -m 755 "$tmp/speedy" "$dir/speedy"
echo "Installed speedy to $dir/speedy"

case ":$PATH:" in
  *":$dir:"*) ;;
  *) echo "Add $dir to your PATH to run it as 'speedy'." ;;
esac
