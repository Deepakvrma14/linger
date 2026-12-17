#!/bin/zsh
# Puts the app that build.sh made into Applications and starts it, in place of a copy that is already running. Open terminals keep running.
set -euo pipefail
cd "${0:A:h}/.."
[[ -d .build/Linger.app ]] || ./scripts/build.sh
if [[ -e /Applications/Linger.app && ! -w /Applications/Linger.app/Contents ]]; then
  echo "The copy in Applications came from the installer package, so only an administrator can replace it."
  echo "Open the package in package/ instead, or drag the old copy to the Trash first."
  exit 1
fi
pkill -x Linger || true
for i in {1..50}; do pgrep -qx Linger || break; sleep 0.1; done
if pgrep -qx Linger; then echo "Linger is still open. Maybe it asks about changes in a database that aren't saved. Quit it and try again."; exit 1; fi
rm -rf /Applications/Linger.app
ditto .build/Linger.app /Applications/Linger.app
open /Applications/Linger.app
echo "Installed and started /Applications/Linger.app"
