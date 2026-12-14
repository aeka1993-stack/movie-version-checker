#!/bin/bash
# Optional: only needed if you want to share the app with OTHER Macs without Gatekeeper warnings.
# Requires an Apple Developer account ($99/year), a "Developer ID Application" certificate,
# and a notarytool keychain profile:
#   xcrun notarytool store-credentials "mvc-notary" --apple-id you@example.com --team-id TEAMID --password <app-specific-password>
# Usage:
#   DEV_ID="Developer ID Application: Your Name (TEAMID)" ./build.command
#   ./notarize.command mvc-notary
set -euo pipefail
cd "$(dirname "$0")"
PROFILE="${1:?usage: ./notarize.command <notarytool-profile>}"
APP="dist/Movie Version Checker.app"
ZIP="dist/MovieVersionChecker-notarize.zip"
ditto -c -k --keepParent "$APP" "$ZIP"
xcrun notarytool submit "$ZIP" --keychain-profile "$PROFILE" --wait
xcrun stapler staple "$APP"
echo "Notarized and stapled: $APP"
