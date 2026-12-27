#!/bin/bash
# Builds build/Pytoplasm.app. Pass --install to quit Pytoplasm, put the new one in /Applications and open it.
set -euo pipefail
cd "$(dirname "$0")/.."

swift build -c release --product Pytoplasm
APP="build/Pytoplasm.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/Pytoplasm "$APP/Contents/MacOS/Pytoplasm"
# The math fonts. SwiftPM looks for its bundles in Resources.
BIN="$(swift build -c release --show-bin-path)"
cp -R "$BIN/SwiftMath_SwiftMath.bundle" "$APP/Contents/Resources/"
# The tutor's skills, a Claude Code plugin.
cp -R "$BIN/Pytoplasm_NotebookKit.bundle" "$APP/Contents/Resources/"
test -f "$APP/Contents/Resources/Pytoplasm_NotebookKit.bundle/Contents/Resources/pytoplasm-tutor/.claude-plugin/plugin.json"
# The logos of the libraries a notebook imports.
cp -R "$BIN/Pytoplasm_Pytoplasm.bundle" "$APP/Contents/Resources/"
test -f "$APP/Contents/Resources/Pytoplasm_Pytoplasm.bundle/Contents/Resources/LibraryLogos/numpy.svg"
# Absolute paths: actool can resolve relative ones in the folder of another project it compiled for before.
xcrun actool "$PWD/Resources/Assets.xcassets" "$PWD/Resources/AppIcon.icon" --compile "$PWD/$APP/Contents/Resources" \
    --platform macosx --minimum-deployment-target 27.0 --accent-color AccentColor --app-icon AppIcon \
    --output-partial-info-plist "$PWD/build/assets.plist" > /dev/null
test -f "$APP/Contents/Resources/Assets.car"
test -f "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleName</key><string>Pytoplasm</string>
    <key>NSAccentColorName</key><string>AccentColor</string>
    <key>CFBundleExecutable</key><string>Pytoplasm</string>
    <key>CFBundleIdentifier</key><string>local.notebooks.native</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIconName</key><string>AppIcon</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>CFBundleDocumentTypes</key>
    <array><dict>
        <key>CFBundleTypeName</key><string>Jupyter Notebook</string>
        <key>CFBundleTypeRole</key><string>Editor</string>
        <key>LSHandlerRank</key><string>Alternate</string>
        <key>CFBundleTypeExtensions</key><array><string>ipynb</string></array>
        <key>LSItemContentTypes</key><array><string>org.jupyter.ipynb</string></array>
    </dict></array>
    <key>UTImportedTypeDeclarations</key>
    <array><dict>
        <key>UTTypeIdentifier</key><string>org.jupyter.ipynb</string>
        <key>UTTypeDescription</key><string>Jupyter Notebook</string>
        <key>UTTypeConformsTo</key><array><string>public.json</string></array>
        <key>UTTypeTagSpecification</key>
        <dict><key>public.filename-extension</key><array><string>ipynb</string></array></dict>
    </dict></array>
    <key>UTExportedTypeDeclarations</key>
    <array><dict>
        <key>UTTypeIdentifier</key><string>local.notebooks.native.notebook</string>
        <key>UTTypeDescription</key><string>Notebook dragged in Pytoplasm</string>
        <key>UTTypeConformsTo</key><array><string>public.data</string></array>
    </dict><dict>
        <key>UTTypeIdentifier</key><string>local.notebooks.native.cell</string>
        <key>UTTypeDescription</key><string>Cell dragged in Pytoplasm</string>
        <key>UTTypeConformsTo</key><array><string>public.data</string></array>
    </dict></array>
    <key>LSMinimumSystemVersion</key><string>27.0</string>
    <key>LSMultipleInstancesProhibited</key><true/>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSAppTransportSecurity</key>
    <dict><key>NSAllowsLocalNetworking</key><true/></dict>
</dict>
</plist>
PLIST
# A release sets its version from its tag.
if [[ -n "${VERSION:-}" ]]; then
    plutil -replace CFBundleShortVersionString -string "$VERSION" "$APP/Contents/Info.plist"
fi
codesign --force --sign - "$APP"
codesign --verify --strict "$APP"
plutil -lint "$APP/Contents/Info.plist"

if [[ "${1:-}" == "--install" ]]; then
    ID="local.notebooks.native"
    # Quit the running Pytoplasm the normal way, so that it stops its kernels and can ask about unsaved work.
    # Jupy is its earlier name.
    if pgrep -xq 'Pytoplasm|Jupy'; then
        osascript -e "tell application id \"$ID\" to quit" > /dev/null || true
        for _ in {1..60}; do pgrep -xq 'Pytoplasm|Jupy' || break; sleep 0.5; done
        if pgrep -xq 'Pytoplasm|Jupy'; then
            echo "Pytoplasm is still open, perhaps asking about unsaved work. Close it and run this again." >&2
            exit 1
        fi
    fi
    for name in Pytoplasm Jupy; do rm -rf "/Applications/$name.app" "$HOME/Applications/$name.app"; done
    cp -R "$APP" /Applications/
    echo "Installed /Applications/Pytoplasm.app"
    # By its path: right after the copy, macOS may not know it by its bundle identifier yet.
    open /Applications/Pytoplasm.app
fi
