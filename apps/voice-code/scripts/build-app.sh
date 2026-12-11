#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
bin_dir="$(swift build -c release --show-bin-path)"
app="${1:-$HOME/Applications/VoiceCode.app}"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$bin_dir/VoiceCode" "$app/Contents/MacOS/VoiceCode"
cp -R "$bin_dir/VoiceCode_VoiceCode.bundle" "$app/Contents/Resources/"
cp Info.plist "$app/Contents/Info.plist"
xattr -cr "$app"
codesign --force --deep --sign - "$app"
codesign --verify --deep --strict "$app"
printf 'Built %s\n' "$app"
