#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift format lint --strict --recursive Sources Tests Package.swift
bundle_dir="$(mktemp -d "${TMPDIR:-/tmp}/voicecode-check.XXXXXX")"
trap 'rm -rf "$bundle_dir"' EXIT
# The macOS CI image can spend several seconds on its first system Python
# launch. Exercise the real parser before parallel tests start timing children.
check_parse() {
  local expected="$1" actual
  cat > "$bundle_dir/snippet"
  actual="$(/usr/bin/python3 -I -S -B Sources/VoiceCode/Resources/check_python.py "$bundle_dir/snippet")"
  if [[ "$actual" != "$expected" ]]; then
    printf 'Python syntax check expected %s, received %s\n' "$expected" "$actual" >&2
    return 1
  fi
}
check_parse ok <<'PY'
raise RuntimeError("A syntax check must not execute its input")
PY
check_parse 2 <<'PY'
def total(values):
    return sum(values]]
PY

# An incremental XCTest bundle can keep yesterday's resources even after a
# successful rebuild. Exercise a fresh copy of the parser and Neovim bridge.
swift test --scratch-path "$bundle_dir/tests"
nvim --headless -u NONE -l Tests/neovim.lua
bash scripts/build-app.sh "$bundle_dir/VoiceCode.app"
