#!/bin/zsh
# Genera SysPulse.icns dall'icona disegnata in make-icon.m (niente dipendenze esterne).
set -e
cd "$(dirname "$0")"
clang -fobjc-arc -framework Cocoa -o make-icon make-icon.m
./make-icon icon-1024.png
rm -rf SysPulse.iconset && mkdir SysPulse.iconset
for s in 16 32 128 256 512; do
  sips -z $s $s icon-1024.png --out SysPulse.iconset/icon_${s}x${s}.png >/dev/null
  sips -z $((s*2)) $((s*2)) icon-1024.png --out SysPulse.iconset/icon_${s}x${s}@2x.png >/dev/null
done
iconutil -c icns SysPulse.iconset -o SysPulse.icns
rm -rf SysPulse.iconset make-icon
echo "OK -> SysPulse.icns"
