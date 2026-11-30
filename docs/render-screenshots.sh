#!/bin/zsh
# Renders the README images into docs/ from sample data (see render-screenshots.m).
# English UI and US number formatting, whatever the system language is.
set -e
cd "$(dirname "$0")/.."
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
clang -fobjc-arc -O2 -Wall -mmacosx-version-min=13.0 -I. -framework Cocoa -framework IOKit \
  -o "$OUT/render" docs/render-screenshots.m SPModule.m SPMemoryView.m SPViews.m
"$OUT/render" docs -AppleLanguages '(en)' -AppleLocale en_US
tools/render-ram.sh "$OUT/ram" -AppleLanguages '(en)' -AppleLocale en_US
cp "$OUT/ram/ram-tight-dark.png" docs/memory.png
# strip any metadata the encoder may have written
if command -v exiftool >/dev/null; then exiftool -q -all= -overwrite_original docs/*.png; fi
