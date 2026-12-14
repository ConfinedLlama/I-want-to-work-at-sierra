#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift format lint --strict --recursive Sources Tests Package.swift
bundle_dir="$(mktemp -d "${TMPDIR:-/tmp}/voicecode-check.XXXXXX")"
trap 'rm -rf "$bundle_dir"' EXIT
# An incremental XCTest bundle can keep yesterday's resources even after a
# successful rebuild. Exercise a fresh copy of the parser and Neovim bridge.
swift test --scratch-path "$bundle_dir/tests"
nvim --headless -u NONE -l Tests/neovim.lua
bash scripts/build-app.sh "$bundle_dir/VoiceCode.app"
