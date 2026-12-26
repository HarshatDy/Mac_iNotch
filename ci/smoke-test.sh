#!/bin/bash
# Installs the package like a user would, then checks the real Release app launches and stays up.
# Usage: ci/smoke-test.sh <version>      (CI only: it replaces /Applications/Notcheee.app)
set -euo pipefail
[[ "${CI:-}" == true ]] || { echo "error: this replaces /Applications/Notcheee.app, so it only runs in CI" >&2; exit 2; }
VERSION="${1:?usage: ci/smoke-test.sh <version>}"
cd "$(dirname "$0")/.."
APP=/Applications/Notcheee.app

stays_up() {
    local pid=""
    for _ in {1..30}; do pid="$(pgrep -x Notcheee || true)"; [[ -n "$pid" ]] && break; sleep 1; done
    [[ -n "$pid" ]] || { echo "error: Notcheee didn't start ($1)" >&2; exit 1; }
    sleep 20
    if [[ "$(pgrep -x Notcheee || true)" != "$pid" ]]; then
        echo "error: Notcheee crashed or quit within 20 s ($1)" >&2
        find ~/Library/Logs/DiagnosticReports -name 'Notcheee*' -exec head -c 6000 {} \; 2>/dev/null || true
        exit 1
    fi
    echo "==> OK: $1"
}

sudo installer -pkg build/dist/Notcheee.pkg -target /
[[ "$(plutil -extract CFBundleShortVersionString raw "$APP/Contents/Info.plist")" == "$VERSION" ]]
codesign --verify --deep --strict "$APP"
stays_up "first launch, opened by the installer"
sudo installer -pkg build/dist/Notcheee.pkg -target /
stays_up "reinstall over a running copy"
