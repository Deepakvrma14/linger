#!/bin/zsh
# Fills an app's Resources folder: icon, shell hooks, the program that keeps terminals running, and its Linux versions for machines.
set -euo pipefail
cd "${0:A:h}/.."
to=$1; version=1.0.2; work=$(mktemp -d); trap 'rm -rf "$work"' EXIT
mkdir -p "$to/machines"
(cd Vendor/zmx && shasum -a 256 -c checksums.txt >/dev/null)
for arch in aarch64 x86_64; do mkdir "$work/$arch"; tar -xzf Vendor/zmx/zmx-$version-macos-$arch.tar.gz -C "$work/$arch"; done
lipo -create "$work"/*/zmx -output "$to/zmx"; chmod 755 "$to/zmx"
for arch in aarch64 x86_64; do tar -xzOf Vendor/zmx/zmx-$version-linux-$arch.tar.gz zmx | gzip -9n > "$to/machines/zmx-$version-linux-$arch.gz"; done
rm -rf "$to/shell"; ditto Resources/shell "$to/shell"; find "$to/shell" -name .DS_Store -delete
rm -rf "$to/phone"; ditto Resources/phone "$to/phone"; find "$to/phone" -name .DS_Store -delete
cp Vendor/zmx/LICENSE "$to/zmx licence.txt"; cp Vendor/SwiftTerm/LICENSE "$to/SwiftTerm licence.txt"
[[ -f Resources/AppIcon.icns ]] && cp Resources/AppIcon.icns "$to/"
true
