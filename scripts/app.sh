#!/bin/sh
# Tokenglass.app üretir (yerel kullanım, ad-hoc imza): scripts/app.sh → .build/Tokenglass.app
set -eu
cd "$(dirname "$0")/.."
swift build -c release --product Tokenglass
BIN="$(swift build -c release --show-bin-path)"
APP=.build/Tokenglass.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/Tokenglass" "$APP/Contents/MacOS/Tokenglass"
mkdir -p "$APP/Contents/Frameworks"
rm -rf "$APP/Contents/Frameworks/Sparkle.framework"
ditto "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
cp Info.plist "$APP/Contents/Info.plist"
cp assets/AppIcon.icns "$APP/Contents/Resources/"
cp assets/engine.m4a "$APP/Contents/Resources/"
# Yerel sürümün kimliği ayrı: ayarları dağıtılan sürümle karışmaz.
plutil -replace CFBundleIdentifier -string local.tokenglass "$APP/Contents/Info.plist"
# Yerel sürüm kendini yayınlanan sürümle değiştirmesin.
plutil -remove SUFeedURL "$APP/Contents/Info.plist"
codesign --force --sign - "$APP/Contents/Frameworks/Sparkle.framework"
codesign --force --sign - "$APP"
echo "$PWD/$APP"
