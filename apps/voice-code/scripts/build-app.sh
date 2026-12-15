#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
bin_dir="$(swift build -c release --show-bin-path)"
app="${1:-$HOME/Applications/VoiceCode.app}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin_dir/VoiceCode" "$app/Contents/MacOS/VoiceCode"
cp Info.plist "$app/Contents/Info.plist"
# SwiftPM's native and Swift Build engines use different bundle layouts.
# Ship the scripts directly so the app never needs a build-directory fallback.
for resource in neovim.lua check_python.py; do
  source_file="Sources/VoiceCode/Resources/$resource"
  destination="$app/Contents/Resources/$resource"
  cp "$source_file" "$destination"
  cmp "$source_file" "$destination"
done
xattr -cr "$app"
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
printf 'Built %s\n' "$app"
