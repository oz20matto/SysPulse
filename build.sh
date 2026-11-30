#!/bin/zsh
# Build SysPulse and create the SysPulse.app bundle (menu-bar only).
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
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key>
  <array>
    <string>en</string>
    <string>it</string>
  </array>
</dict>
</plist>
PLIST

# -mmacosx-version-min must match the plist's LSMinimumSystemVersion
# (13.0: SMAppService for launch at login).
clang -fobjc-arc -O2 -Wall -mmacosx-version-min=13.0 \
  -framework Cocoa -framework IOKit -framework SystemConfiguration -framework ServiceManagement \
  -o "$MACOS/SysPulse" \
  main.m SPAppDelegate.m SPModule.m SPMemoryView.m SPSampler.m SPSMC.m SPViews.m

[ -f SysPulse.icns ] || ./make-icon.sh
cp SysPulse.icns "$RES/SysPulse.icns"
rm -rf "$RES/en.lproj" "$RES/it.lproj"
cp -R en.lproj it.lproj "$RES/"

# Signing: use the local certificate named in SYSPULSE_SIGN_IDENTITY if it is in the keychain,
# otherwise ad-hoc. SysPulse does not ask for TCC permissions, so ad-hoc is fine too.
IDENTITY="${SYSPULSE_SIGN_IDENTITY:-}"
if [ -n "$IDENTITY" ] && security find-identity 2>/dev/null | grep -qF "$IDENTITY"; then
  codesign --force --sign "$IDENTITY" "$APP" >/dev/null 2>&1 && echo "signed with \"$IDENTITY\""
else
  codesign --force --sign - "$APP" >/dev/null 2>&1 || true
  echo "ad-hoc signature"
fi

echo "OK -> $APP"

# Install/update the copy in /Applications (in place, then relaunch if it was running).
# --install creates it the first time.
if [ -d "/Applications/SysPulse.app" ] || [ "$1" = "--install" ]; then
  WAS_RUNNING=$(pgrep -x SysPulse >/dev/null && echo yes || echo no)
  pkill -x SysPulse 2>/dev/null || true; sleep 0.4
  mkdir -p "/Applications/SysPulse.app"
  rsync -a --delete "$APP/" "/Applications/SysPulse.app/" && echo "updated /Applications/SysPulse.app"
  if [ "$WAS_RUNNING" = "yes" ] || [ "$1" = "--install" ]; then open "/Applications/SysPulse.app"; echo "launched"; fi
fi
