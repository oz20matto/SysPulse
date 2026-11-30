#!/bin/zsh
# Renders the memory panel from sample data: tools/render-ram.sh [out folder] [-AppleLanguages '(it)']
set -e
cd "$(dirname "$0")/.."
OUT="${1:-/tmp/syspulse-ram}"; shift || true
mkdir -p "$OUT"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
BIN="$TMP/render-ram"
clang -fobjc-arc -O2 -Wall -mmacosx-version-min=13.0 -I. -framework Cocoa -framework IOKit \
  -o "$BIN" tools/render-ram.m SPMemoryView.m SPModule.m SPViews.m
# a bundle-less binary finds the strings only through the lproj next to it
cp -R en.lproj it.lproj "$(dirname "$BIN")/"
"$BIN" "$OUT" "$@"
