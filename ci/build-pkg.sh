#!/bin/bash
# Builds the Release app and wraps it in an installer: build/dist/Notcheee.pkg
# Usage: ci/build-pkg.sh <version> [build-number]     e.g. ci/build-pkg.sh 0.4.0 12
#
# The app is ad-hoc signed (no Apple account needed), so macOS asks for a one-time
# "Open Anyway" when the package was downloaded with a browser.
set -euo pipefail
VERSION="${1:?usage: ci/build-pkg.sh <version> [build-number]}"
BUILD="${2:-1}"
[[ "$VERSION" =~ ^[0-9]+\.[0-9]+(\.[0-9]+)?$ ]] || { echo "error: version must look like 0.4.0" >&2; exit 2; }
[[ "$BUILD" =~ ^[0-9]+$ ]] || { echo "error: build number must be a whole number" >&2; exit 2; }
cd "$(dirname "$0")/.."

DIST=build/dist
rm -rf "$DIST"
mkdir -p "$DIST/root"

echo "==> Building Notcheee $VERSION ($BUILD), Release, Apple silicon + Intel"
xcodebuild build \
    -project NotchWidget/NotchWidget.xcodeproj -scheme NotchWidget -configuration Release \
    -destination 'generic/platform=macOS' -derivedDataPath build/ci -quiet \
    CODE_SIGN_IDENTITY=- DEVELOPMENT_TEAM= CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
    MARKETING_VERSION="$VERSION" CURRENT_PROJECT_VERSION="$BUILD"
APP="$DIST/root/Notcheee.app"
ditto build/ci/Build/Products/Release/Notcheee.app "$APP"

echo "==> Checking the app"
codesign --verify --deep --strict "$APP"
ENTITLEMENTS="$(codesign -d --entitlements - "$APP" 2>/dev/null)"
[[ "$ENTITLEMENTS" == *automation.apple-events* ]] || { echo "error: entitlements are missing" >&2; exit 1; }
[[ "$ENTITLEMENTS" != *get-task-allow* ]] || { echo "error: debug entitlement in a release build" >&2; exit 1; }
lipo "$APP/Contents/MacOS/Notcheee" -verify_arch arm64 x86_64
[[ "$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")" == "$VERSION" ]]
[[ "$(plutil -extract CFBundleIdentifier raw "$APP/Contents/Info.plist")" == com.harshat.NotchWidget ]]

echo "==> Packaging"
# Not relocatable: otherwise Installer updates any other copy it finds instead of /Applications.
# Not version-checked: otherwise it silently skips the app when an equal or newer version is installed.
pkgbuild --analyze --root "$DIST/root" "$DIST/component.plist" >/dev/null
plutil -replace 0.BundleIsRelocatable -bool NO "$DIST/component.plist"
plutil -replace 0.BundleIsVersionChecked -bool NO "$DIST/component.plist"
pkgbuild --root "$DIST/root" --component-plist "$DIST/component.plist" \
    --identifier com.harshat.NotchWidget.pkg --version "$VERSION" \
    --install-location /Applications --scripts ci/pkg-scripts "$DIST/app.pkg" >/dev/null

cat > "$DIST/distribution.xml" <<XML
<?xml version="1.0" encoding="utf-8"?>
<installer-gui-script minSpecVersion="2">
    <title>Notcheee $VERSION</title>
    <options customize="never" require-scripts="false" hostArchitectures="arm64,x86_64"/>
    <domains enable_localSystem="true"/>
    <volume-check><allowed-os-versions><os-version min="26.0"/></allowed-os-versions></volume-check>
    <choices-outline><line choice="app"/></choices-outline>
    <choice id="app" title="Notcheee"><pkg-ref id="com.harshat.NotchWidget.pkg"/></choice>
    <pkg-ref id="com.harshat.NotchWidget.pkg" version="$VERSION">app.pkg</pkg-ref>
</installer-gui-script>
XML
productbuild --distribution "$DIST/distribution.xml" --package-path "$DIST" "$DIST/Notcheee.pkg" >/dev/null
rm -rf "$DIST/root" "$DIST/app.pkg" "$DIST/component.plist" "$DIST/distribution.xml"
echo "==> Done: $DIST/Notcheee.pkg"
