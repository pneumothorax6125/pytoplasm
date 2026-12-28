#!/bin/bash
# Makes build/Pytoplasm.dmg from build/Pytoplasm.app: the app beside a shortcut to Applications, to drag it onto.
set -euo pipefail
cd "$(dirname "$0")/.."

STAGE="build/dmg"
rm -rf "$STAGE" build/Pytoplasm.dmg
mkdir -p "$STAGE"
# ditto keeps the signature and the symlinks intact.
ditto build/Pytoplasm.app "$STAGE/Pytoplasm.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname Pytoplasm -srcfolder "$STAGE" -format UDZO -quiet build/Pytoplasm.dmg
rm -rf "$STAGE"
hdiutil verify -quiet build/Pytoplasm.dmg
