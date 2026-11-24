#!/bin/zsh
# Compila SysPulse e crea il bundle SysPulse.app (menu-bar only).
set -e
cd "$(dirname "$0")"

APP="SysPulse.app"
MACOS="$APP/Contents/MacOS"
RES="$APP/Contents/Resources"

mkdir -p "$MACOS" "$RES"

cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key>            <string>SysPulse</string>
  <key>CFBundleDisplayName</key>     <string>SysPulse</string>
  <key>CFBundleIdentifier</key>      <string>com.local.syspulse</string>
  <key>CFBundleVersion</key>         <string>0.1</string>
  <key>CFBundleShortVersionString</key><string>0.1</string>
  <key>CFBundleExecutable</key>      <string>SysPulse</string>
  <key>CFBundleIconFile</key>        <string>SysPulse</string>
  <key>CFBundlePackageType</key>     <string>APPL</string>
  <key>LSMinimumSystemVersion</key>  <string>13.0</string>
  <key>LSUIElement</key>             <true/>
  <key>NSPrincipalClass</key>        <string>NSApplication</string>
  <key>NSHumanReadableCopyright</key><string>Ozon LLP · ozonllp.com</string>
</dict>
</plist>
PLIST

# -mmacosx-version-min deve combaciare con LSMinimumSystemVersion del plist
# (13.0: SMAppService per l'avvio all'accesso).
clang -fobjc-arc -O2 -Wall -mmacosx-version-min=13.0 \
  -framework Cocoa -framework IOKit -framework SystemConfiguration -framework ServiceManagement \
  -o "$MACOS/SysPulse" \
  main.m SPAppDelegate.m SPModule.m SPSampler.m SPSMC.m SPViews.m

[ -f SysPulse.icns ] || ./make-icon.sh
cp SysPulse.icns "$RES/SysPulse.icns"

# Firma: riusa un certificato locale stabile se c'è (lo stesso di BrightSync),
# altrimenti ad-hoc. SysPulse non chiede permessi TCC, quindi va bene anche ad-hoc.
IDENTITY="${SYSPULSE_SIGN_IDENTITY:-BrightSync Self-Signed}"
if security find-identity 2>/dev/null | grep -q "$IDENTITY"; then
  codesign --force --sign "$IDENTITY" "$APP" >/dev/null 2>&1 && echo "firmato con \"$IDENTITY\""
else
  codesign --force --sign - "$APP" >/dev/null 2>&1 || true
  echo "firma ad-hoc"
fi

echo "OK -> $APP"

# Installa/aggiorna la copia in /Applications (in-place, poi riavvia se girava).
# --install la crea la prima volta.
if [ -d "/Applications/SysPulse.app" ] || [ "$1" = "--install" ]; then
  WAS_RUNNING=$(pgrep -x SysPulse >/dev/null && echo yes || echo no)
  pkill -x SysPulse 2>/dev/null || true; sleep 0.4
  mkdir -p "/Applications/SysPulse.app"
  rsync -a --delete "$APP/" "/Applications/SysPulse.app/" && echo "aggiornata /Applications/SysPulse.app"
  if [ "$WAS_RUNNING" = "yes" ] || [ "$1" = "--install" ]; then open "/Applications/SysPulse.app"; echo "avviata"; fi
fi
