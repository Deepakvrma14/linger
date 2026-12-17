#!/bin/zsh
# Builds the app and makes package/Linger-<version>.pkg, an ordinary installer for any Mac with macOS 14 or later.
set -euo pipefail
cd "${0:A:h}/.."
./scripts/build.sh
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
work=$(mktemp -d); trap 'rm -rf "$work"' EXIT

mkdir -p "$work/root" "$work/resources"
ditto .build/Linger.app "$work/root/Linger.app"
# Without this the installer would "update" any other copy it finds on the disk, wherever that is, instead of using Applications.
pkgbuild --analyze --root "$work/root" "$work/parts.plist" >/dev/null
plutil -replace 0.BundleIsRelocatable -bool NO "$work/parts.plist"
plutil -replace 0.BundleIsVersionChecked -bool NO "$work/parts.plist"
pkgbuild --root "$work/root" --component-plist "$work/parts.plist" --scripts Resources/installer/scripts \
  --identifier local.linger --version "$version" --install-location /Applications "$work/Linger.pkg" >/dev/null

cp Resources/installer/conclusion.html "$work/resources/"
sed "s/VERSION/$version/" Resources/installer/distribution.xml > "$work/distribution.xml"
rm -rf package; mkdir package
productbuild --distribution "$work/distribution.xml" --resources "$work/resources" --package-path "$work" "package/Linger-$version.pkg" >/dev/null
sed "s/VERSION/$version/g" "Resources/installer/Read me.txt" > "package/Read me.txt"
echo "Made package/Linger-$version.pkg ($(du -h "package/Linger-$version.pkg" | cut -f1 | tr -d ' '))"
