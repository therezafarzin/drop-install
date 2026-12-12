#!/bin/bash
# Creates dist/DropInstall.dmg from dist/DropInstall.app and verifies it.
set -euo pipefail
cd "$(dirname "$0")/.."
[ -d dist/DropInstall.app ] || { echo "Run scripts/build.sh first."; exit 1; }
STAGE="$(mktemp -d)"; trap 'rm -rf "$STAGE"' EXIT
ditto dist/DropInstall.app "$STAGE/DropInstall.app"
ln -s /Applications "$STAGE/Applications"
rm -f dist/DropInstall.dmg
hdiutil create -volname "DropInstall" -srcfolder "$STAGE" -ov -format UDZO dist/DropInstall.dmg
hdiutil verify dist/DropInstall.dmg
echo "Created and verified dist/DropInstall.dmg"
