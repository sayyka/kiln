#!/bin/bash
# Builds Kiln and puts it in the Applications folder inside your home folder.
#   bash build.sh            build, install and open
#   bash build.sh --remove   quit and delete Kiln and its settings
set -e
cd "$(dirname "$0")"
ID=local.kiln.equalizer
APP="$HOME/Applications/Kiln.app"

if [ "$1" = "--remove" ]; then
  pkill -x Kiln || true
  rm -rf "$APP"
  defaults delete $ID 2>/dev/null || true
  tccutil reset All $ID >/dev/null 2>&1 || true
  echo "Kiln removed."; exit 0
fi

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Apple's developer tools are missing. Opening the installer: click Install, wait, then run this again."
  xcode-select --install || true
  exit 1
fi
if [ "$(printf '14.4\n%s\n' "$(sw_vers -productVersion)" | sort -V | head -1)" != "14.4" ]; then
  echo "Kiln needs macOS 14.4 or later."; exit 1
fi

OUT="$(mktemp -d)"; trap 'rm -rf "$OUT"' EXIT
TARGET="$(uname -m)-apple-macos14.4"
mkdir -p "$OUT/Kiln.app/Contents/MacOS"
echo "Building..."
xcrun clang -O2 -target "$TARGET" -c KilnCore.c -o "$OUT/core.o"
xcrun swiftc -O -swift-version 5 -target "$TARGET" -module-name Kiln -import-objc-header KilnCore.h \
  main.swift Model.swift AudioEngine.swift Panel.swift "$OUT/core.o" \
  -framework AppKit -framework SwiftUI -framework CoreAudio -framework AudioToolbox -framework ServiceManagement \
  -o "$OUT/Kiln.app/Contents/MacOS/Kiln"
cp Info.plist "$OUT/Kiln.app/Contents/Info.plist"
codesign --force --sign - "$OUT/Kiln.app"

pkill -x Kiln && sleep 1 || true
# macOS ties the sound permission to this exact build, so a rebuild has to ask again.
tccutil reset All $ID >/dev/null 2>&1 || true
mkdir -p "$HOME/Applications"
rm -rf "$APP"
cp -R "$OUT/Kiln.app" "$APP"
open "$APP"
echo "Done. Look for the sliders icon in the menu bar, and click Allow when macOS asks about audio."
