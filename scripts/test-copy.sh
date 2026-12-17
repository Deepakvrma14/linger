#!/bin/zsh
# Makes "Linger Test.app" with its own identity in the given folder. It keeps its files there too, so the real app and its terminals are never touched.
set -euo pipefail
cd "${0:A:h}/.."
folder=$1; app="$folder/Linger Test.app"; kind=${2:-debug}
swift build -c $kind --disable-automatic-resolution --product Linger 2>&1 | grep -E "error:" | head -20 || true
mkdir -p "$app/Contents/MacOS"
cp "$(swift build -c $kind --disable-automatic-resolution --product Linger --show-bin-path)/Linger" "$app/Contents/MacOS/Linger Test"
[[ -f "$app/Contents/Resources/zmx" ]] || { ./scripts/resources.sh "$app/Contents/Resources"; codesign --force --sign - --timestamp=none "$app/Contents/Resources/zmx" 2>/dev/null; }
rm -rf "$app/Contents/Resources/shell"; ditto Resources/shell "$app/Contents/Resources/shell"
sed -e 's/<string>local.linger</<string>local.linger.test</' -e 's/<string>Linger</<string>Linger Test</g' Resources/Info.plist > "$app/Contents/Info.plist"
codesign --force --sign - --timestamp=none "$app" 2>/dev/null
echo "$app"
