#!/bin/bash
# Builds ThinkBookVPC.kext, ThinkBookToolbox.app and tbctl into ./dist
set -euo pipefail
cd "$(dirname "$0")"
rm -rf dist && mkdir -p dist

echo "==> kext"
make -C kext clean all
cp -R kext/build/ThinkBookVPC.kext dist/

echo "==> app + tbctl"
(cd app && swift build ${SWIFT_BUILD_FLAGS:-} -c release --arch x86_64)
BIN=app/.build/x86_64-apple-macosx/release
APP=dist/ThinkBookToolbox.app
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
# App icon: assets/AppIcon.icon is the Icon Composer (Liquid Glass) document. Xcode 26's actool
# compiles it into Assets.car + AppIcon.icns. Older Xcode (e.g. the CI runner) falls back to
# assets/AppIcon-1024.png, a flat render of the same icon exported with ictool.
RES="$PWD/$APP/Contents/Resources"   # actool needs absolute paths
if ! xcrun actool "$PWD/assets/AppIcon.icon" --compile "$RES" --platform macosx --minimum-deployment-target 13.0 \
       --app-icon AppIcon --output-partial-info-plist "$(mktemp)" >/dev/null 2>&1 || [ ! -f "$RES/Assets.car" ]; then
  echo "    (actool cannot compile .icon here; using the flat PNG icon)"
  rm -f "$RES/Assets.car"
  ICONSET=$(mktemp -d /tmp/tbicon.XXXXXX)/AppIcon.iconset && mkdir -p "$ICONSET"
  for sz in 16 32 128 256 512; do
    sips -z $sz $sz assets/AppIcon-1024.png --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
    sips -z $((sz*2)) $((sz*2)) assets/AppIcon-1024.png --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
  done
  # macOS 26's iconutil rejects 16-bit PNGs; write the .icns by hand then (PNG chunks).
  if ! iconutil -c icns "$ICONSET" -o "$RES/AppIcon.icns" 2>/dev/null; then
    python3 - "$ICONSET" "$RES/AppIcon.icns" <<'PY'
import os, struct, sys
d, out = sys.argv[1], sys.argv[2]
mapping = [
    (b"icp4", "icon_16x16.png"), (b"icp5", "icon_32x32.png"),
    (b"ic11", "icon_16x16@2x.png"), (b"ic12", "icon_32x32@2x.png"),
    (b"ic07", "icon_128x128.png"), (b"ic13", "icon_128x128@2x.png"),
    (b"ic08", "icon_256x256.png"), (b"ic14", "icon_256x256@2x.png"),
    (b"ic09", "icon_512x512.png"), (b"ic10", "icon_512x512@2x.png"),
]
chunks = bytearray()
for tag, fn in mapping:
    data = open(os.path.join(d, fn), "rb").read()
    chunks += tag + struct.pack(">I", 8 + len(data)) + data
open(out, "wb").write(b"icns" + struct.pack(">I", 8 + len(chunks)) + chunks)
PY
  fi
  rm -rf "$(dirname "$ICONSET")"
fi
cp "$BIN/ThinkBookToolbox" "$APP/Contents/MacOS/"

# App Intents (Shortcuts actions in the app, Control Center controls in the widget). Xcode runs
# appintentsmetadataprocessor to write Metadata.appintents into the bundle; without it Shortcuts
# and Control Center can't see the intents. We do the same by hand: compile the module once more
# with -emit-const-values-path (the compiler's record of the intents' static values), then run
# the processor. Skipped with a note if this Xcode lacks the tool (e.g. an old CI runner).
SDK=$(xcrun --show-sdk-path --sdk macosx)
TOOLCHAIN=$(dirname "$(dirname "$(dirname "$(xcrun -f swiftc)")")")
XCODE_BUILD=$( (xcodebuild -version 2>/dev/null || true) | awk '/Build version/ {print $3}' )
INTENTS_TMP=$(mktemp -d)
echo '["AppIntent","SetValueIntent","EntityQuery","AppEntity","TransientEntity","AppEnum","AppShortcutProviding","AppShortcutsProvider","AnyResolverProviding","AppIntentsPackage","DynamicOptionsProvider","_IntentValueRepresentable","_AssistantIntentsProvider","IntentValueQuery","Resolver"]' > "$INTENTS_TMP/protocols.json"
# intents_metadata <name> <deployment-target> <output dir> <extra swiftc args...> -- <sources...>
intents_metadata() {
  local name=$1 dt=$2 out=$3; shift 3
  local args=() srcs=()
  while [ "$1" != "--" ]; do args+=("$1"); shift; done; shift
  for f in "$@"; do srcs+=("$PWD/$f"); done
  if ! xcrun -f appintentsmetadataprocessor >/dev/null 2>&1; then
    echo "    (no appintentsmetadataprocessor: $name intents left out)"; return 0
  fi
  local w="$INTENTS_TMP/$name"; mkdir -p "$w"
  xcrun swiftc -c -wmo -Onone -parse-as-library -module-name "$name" -target "x86_64-apple-macos$dt" -sdk "$SDK" \
    "${args[@]}" -emit-const-values-path "$w/$name.swiftconstvalues" \
    -Xfrontend -const-gather-protocols-file -Xfrontend "$INTENTS_TMP/protocols.json" \
    "${srcs[@]}" -o "$w/$name.o"
  printf '%s\n' "${srcs[@]}" > "$w/sources.txt"
  echo "$w/$name.swiftconstvalues" > "$w/constvals.txt"
  xcrun appintentsmetadataprocessor --output "$out" --toolchain-dir "$TOOLCHAIN" --module-name "$name" \
    --sdk-root "$SDK" --xcode-version "${XCODE_BUILD:-17F113}" --platform-family macOS --deployment-target "$dt" \
    --target-triple "x86_64-apple-macos$dt" --source-file-list "$w/sources.txt" --swift-const-vals-list "$w/constvals.txt" \
    --binary-file "$w/$name.o" --force --compile-time-extraction --deployment-aware-processing \
    --no-app-shortcuts-localization >/dev/null 2>&1
  [ -d "$out/Metadata.appintents" ] || { echo "error: no App Intents metadata for $name" >&2; exit 1; }
}
echo "==> App Intents metadata (Shortcuts actions)"
intents_metadata ThinkBookToolbox 13.0 "$RES" -I "$BIN/Modules" -Xcc -fmodule-map-file="$PWD/$BIN/CSpeakerDSP.build/module.modulemap" \
  -Xcc -I -Xcc "$PWD/app/Sources/CSpeakerDSP/include" -- app/Sources/ThinkBookToolbox/*.swift
# Localisations (en, zh-Hans): Localizable.strings + InfoPlist.strings
cp -R app/Resources/*.lproj "$RES/"
# Embedded OpenCanopy Theme Studio helper app (Rust + Tauri v2, ships bundled GPL-3.0 TachibanaSherry theme).
# Avoids duplicating the 2.5 MB theme assets in the DMG; falls back to assets/Themes in standalone CI builds.
THEME_STUDIO_APP="${THEME_STUDIO_APP:-../OpenCanopy-Theme-Studio/dist/OpenCanopy Theme Studio.app}"
HELPER_STUDIO=""
if [ -d "$THEME_STUDIO_APP/Contents" ]; then
  echo "==> Embedding OpenCanopy Theme Studio helper"
  mkdir -p "$APP/Contents/Helpers"
  HELPER_STUDIO="$APP/Contents/Helpers/OpenCanopy Theme Studio.app"
  rm -rf "$HELPER_STUDIO"
  cp -R "$THEME_STUDIO_APP" "$HELPER_STUDIO"
  xattr -cr "$HELPER_STUDIO" 2>/dev/null || true
elif [ -d assets/Themes ]; then
  cp -R assets/Themes "$RES/Themes"
fi
cp "$BIN/tbctl" dist/
cat > "$APP/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
	<key>CFBundleExecutable</key><string>ThinkBookToolbox</string>
	<key>CFBundleIconFile</key><string>AppIcon</string>
	<key>CFBundleIconName</key><string>AppIcon</string>
	<key>CFBundleDisplayName</key><string>ThinkBook 16p G6 Toolbox</string>
	<key>CFBundleIdentifier</key><string>local.thinkbook.Toolbox</string>
	<key>CFBundleName</key><string>ThinkBook 16p G6 Toolbox</string>
	<key>CFBundlePackageType</key><string>APPL</string>
	<key>CFBundleShortVersionString</key><string>3.1.5.1</string>
	<key>CFBundleVersion</key><string>30</string>
	<key>NSAudioCaptureUsageDescription</key><string>Speaker tuning passes system audio through the ThinkBook speaker EQ before it reaches the built-in speakers. Nothing is recorded or saved.</string>
	<key>LSMinimumSystemVersion</key><string>13.0</string>
	<key>LSUIElement</key><true/>
</dict>
</plist>
PLIST
# Desktop widget (WidgetKit extension, macOS 14+). Built with swiftc because SwiftPM can't make
# app extensions; it shares only WidgetSnapshot.swift with the app. Like Xcode, link with
# _NSExtensionMain as the entry point: it finds the @main widget and keeps the extension
# running (with the plain Swift main the process exits straight away and the widget is blank).
VERSION=$(/usr/libexec/PlistBuddy -c "Print :CFBundleShortVersionString" "$APP/Contents/Info.plist")
BUILD=$(/usr/libexec/PlistBuddy -c "Print :CFBundleVersion" "$APP/Contents/Info.plist")
APPEX="$APP/Contents/PlugIns/ThinkBookWidget.appex"
mkdir -p "$APPEX/Contents/MacOS" "$APPEX/Contents/Resources"
xcrun swiftc -O -parse-as-library -application-extension -module-name ThinkBookWidget \
  -target x86_64-apple-macos14.0 -sdk "$(xcrun --show-sdk-path --sdk macosx)" \
  app/Widget/ThinkBookWidget.swift app/Widget/Controls.swift app/Sources/ThinkBookKit/WidgetSnapshot.swift \
  -Xlinker -e -Xlinker _NSExtensionMain \
  -o "$APPEX/Contents/MacOS/ThinkBookWidget"
echo "==> App Intents metadata (Control Center controls)"
intents_metadata ThinkBookWidget 14.0 "$APPEX/Contents/Resources" -application-extension -- \
  app/Widget/ThinkBookWidget.swift app/Widget/Controls.swift app/Sources/ThinkBookKit/WidgetSnapshot.swift
cp -R app/Resources/*.lproj "$APPEX/Contents/Resources/"
cat > "$APPEX/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key><string>en</string>
	<key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
	<key>CFBundleDisplayName</key><string>ThinkBook 16p G6 Toolbox</string>
	<key>CFBundleExecutable</key><string>ThinkBookWidget</string>
	<key>CFBundleIdentifier</key><string>local.thinkbook.Toolbox.Widget</string>
	<key>CFBundleName</key><string>ThinkBookWidget</string>
	<key>CFBundlePackageType</key><string>XPC!</string>
	<key>CFBundleShortVersionString</key><string>$VERSION</string>
	<key>CFBundleVersion</key><string>$BUILD</string>
	<key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
	<key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
	<key>LSMinimumSystemVersion</key><string>14.0</string>
	<key>NSExtension</key>
	<dict><key>NSExtensionPointIdentifier</key><string>com.apple.widgetkit-extension</string></dict>
</dict>
</plist>
PLIST
if [ -n "$HELPER_STUDIO" ] && [ -d "$HELPER_STUDIO" ]; then
  codesign --force --deep --sign - "$HELPER_STUDIO"
fi
codesign -f -s - -r='designated => identifier "local.thinkbook.Toolbox.Widget"' \
  --entitlements app/Widget/ThinkBookWidget.entitlements "$APPEX"

# Ad-hoc signatures change with every build, and macOS ties privacy permissions (System Audio
# Recording for speaker tuning) to the signature's requirement. Requiring only the bundle id keeps
# the permission across updates.
codesign -f -s - -r='designated => identifier "local.thinkbook.Toolbox"' "$APP"
codesign -f -s - dist/tbctl
echo "Done: $(ls dist)"
