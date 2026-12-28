#!/usr/bin/env bash
# Verify only the bundle supplied by the caller. No keychain or installed app required.
set -euo pipefail
app="${1:?Usage: verify_signing.sh path/to/Mouseaim.app}"
extension="$app/Contents/PlugIns/FinderSync.appex"
for bundle in "$extension" "$app"; do
  /usr/bin/plutil -lint "$bundle/Contents/Info.plist"
  /usr/bin/codesign --verify --deep --strict "$bundle"
done
for key in CFBundleShortVersionString CFBundleVersion; do
  test "$(/usr/bin/plutil -extract "$key" raw -o - "$app/Contents/Info.plist")" = \
       "$(/usr/bin/plutil -extract "$key" raw -o - "$extension/Contents/Info.plist")"
done
echo "Verified Mouseaim and FinderSync signatures and matching versions."
