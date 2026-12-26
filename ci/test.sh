#!/bin/bash
# Runs the unit tests. Safe to run locally: they use a separate bundle ID, so your own data isn't touched.
# Run with the India region, where the calendar's weekend is only Sunday (a past source of bugs).
# Usage: ci/test.sh
set -euo pipefail
cd "$(dirname "$0")/.."
STATUS=0
rm -rf build/TestResults.xcresult
xcodebuild test \
    -project NotchWidget/NotchWidget.xcodeproj -scheme NotchWidget \
    -destination 'platform=macOS' -derivedDataPath build/ci-tests \
    -testLanguage en -testRegion IN \
    -resultBundlePath build/TestResults.xcresult -quiet || STATUS=$?
xcrun xcresulttool get test-results summary --path build/TestResults.xcresult --compact \
    | python3 -c 'import json,sys; r=json.load(sys.stdin); n=r["totalTestCount"]; print("Tests:", r["result"], "-", r["passedTests"], "of", n, "passed"); [print("FAILED:", f["testIdentifierString"], "-", f["failureText"]) for f in r.get("testFailures", [])]; sys.exit(n == 0 or r["result"] != "Passed")'
exit "$STATUS"
