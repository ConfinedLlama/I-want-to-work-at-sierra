#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
swift format lint --strict --recursive Sources Tests Package.swift
swift test
nvim --headless -u NONE -l Tests/neovim.lua
bundle_dir="$(mktemp -d "${TMPDIR:-/tmp}/voicecode-check.XXXXXX")"
trap 'rm -rf "$bundle_dir"' EXIT
bash scripts/build-app.sh "$bundle_dir/VoiceCode.app"
