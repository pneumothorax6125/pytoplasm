#!/bin/bash
# Publishes a release with Pytoplasm.zip to download: scripts/release.sh 0.1.0
# Needs the GitHub CLI, signed in. Run it on the commit to release, after pushing it.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?Usage: scripts/release.sh 0.1.0}"
VERSION="$VERSION" scripts/build.sh
# ditto keeps the signature and the symlinks intact.
rm -f build/Pytoplasm.zip
ditto -c -k --keepParent build/Pytoplasm.app build/Pytoplasm.zip
gh release create "v$VERSION" build/Pytoplasm.zip --target "$(git rev-parse HEAD)" \
    --title "Pytoplasm $VERSION" --generate-notes
