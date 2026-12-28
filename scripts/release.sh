#!/bin/bash
# Publishes a release with Pytoplasm.dmg to download: scripts/release.sh 0.1.0
# Needs the GitHub CLI, signed in. Run it on the commit to release, after pushing it.
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${1:?Usage: scripts/release.sh 0.1.0}"
VERSION="$VERSION" scripts/build.sh
scripts/dmg.sh
# The same words as the README's, for someone who downloads from the release's page. The list of changes follows them.
NOTES="Pytoplasm needs macOS 27 or later, on a Mac with Apple silicon.

Download Pytoplasm.dmg below, open it and drag Pytoplasm to your Applications folder. The app isn't notarized by Apple, so macOS blocks it the first time you open it. To allow it, open System Settings, go to Privacy & Security, and click Open Anyway next to the message about Pytoplasm. You only do this once."
gh release create "v$VERSION" build/Pytoplasm.dmg --target "$(git rev-parse HEAD)" \
    --title "Pytoplasm $VERSION" --notes "$NOTES" --generate-notes
