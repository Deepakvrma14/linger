#!/bin/zsh
# Builds .build/Linger.app for Apple silicon and Intel, with only Apple's Command Line Tools and nothing from the internet.
# It is kept in a hidden folder so Spotlight never finds this copy instead of the installed one.
set -euo pipefail
cd "${0:A:h}/.."
app=.build/Linger.app
binaries=()
for arch in arm64 x86_64; do
  echo "Building for $arch"
  swift build -c release --disable-automatic-resolution --product Linger --triple $arch-apple-macosx14.0 2>&1 | grep -E "error:|Build of" | tail -3
  binaries+=("$(swift build -c release --disable-automatic-resolution --product Linger --triple $arch-apple-macosx14.0 --show-bin-path)/Linger")
done
rm -rf "$app"; mkdir -p "$app/Contents/MacOS"
lipo -create "${binaries[@]}" -output "$app/Contents/MacOS/Linger"
strip -Sx "$app/Contents/MacOS/Linger" 2>/dev/null
cp Resources/Info.plist "$app/Contents/Info.plist"
./scripts/resources.sh "$app/Contents/Resources"
# Signed for this Mac only ("ad hoc"): no Apple developer account is involved.
codesign --force --sign - --timestamp=none "$app/Contents/Resources/zmx"
codesign --force --sign - --timestamp=none "$app"
codesign --verify --strict "$app"
echo "Built $app: $(lipo -archs "$app/Contents/MacOS/Linger"), $(du -sh "$app" | cut -f1)"
