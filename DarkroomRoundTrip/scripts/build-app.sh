#!/bin/zsh
# Release build → dist/DarkroomRoundTrip.app (executable, Info.plist, String Catalog
# resource bundle), ad-hoc signed, then verified. Never launches the GUI.
set -euo pipefail
root="${0:A:h:h}"
cd "$root"

app_name="DarkroomRoundTrip"
display_name="Darkroom Round-Trip"
bundle_id="com.canghai.darkroomroundtrip"
version="0.1.0"
build_number="1"
resource_bundle="${app_name}_DarkroomCore.bundle"
dist="$root/dist"
app="$dist/$app_name.app"
contents="$app/Contents"

echo "[build-app] swift build -c release -Xswiftc -warnings-as-errors"
swift build -c release -Xswiftc -warnings-as-errors
bin_dir="$(swift build -c release --show-bin-path)"

echo "[build-app] assembling $app"
rm -rf "$app"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp "$bin_dir/$app_name" "$contents/MacOS/$app_name"
chmod +x "$contents/MacOS/$app_name"
# Bundle.module looks in Contents/Resources and calls fatalError if this is missing.
cp -R "$bin_dir/$resource_bundle" "$contents/Resources/$resource_bundle"

# App icon: regenerate AppIcon.icns from the master PNG (AppIcon/icon-master.png).
icon_src="$root/AppIcon/icon-master.png"
if [[ -f "$icon_src" ]]; then
  echo "[build-app] generating AppIcon.icns"
  icon_tmp="$(mktemp -d)"
  iconset="$icon_tmp/AppIcon.iconset"
  mkdir -p "$iconset"
  for spec in "16 icon_16x16.png" "32 icon_16x16@2x.png" "32 icon_32x32.png" "64 icon_32x32@2x.png" "128 icon_128x128.png" "256 icon_128x128@2x.png" "256 icon_256x256.png" "512 icon_256x256@2x.png" "512 icon_512x512.png" "1024 icon_512x512@2x.png"; do
    sips -z ${spec%% *} ${spec%% *} "$icon_src" --out "$iconset/${spec##* }" >/dev/null
  done
  iconutil -c icns "$iconset" -o "$contents/Resources/AppIcon.icns"
  rm -rf "$icon_tmp"
fi

cat > "$contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
    <key>CFBundleDisplayName</key><string>$display_name</string>
    <key>CFBundleExecutable</key><string>$app_name</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIconName</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>$bundle_id</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>$app_name</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$build_number</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.photography</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
PLIST

echo "[build-app] ad-hoc signing"
codesign --force --sign - --timestamp=none "$app"

echo "[build-app] verifying bundle"
plutil -lint "$contents/Info.plist" >/dev/null
[[ "$(plutil -extract CFBundleIdentifier raw "$contents/Info.plist")" == "$bundle_id" ]]
[[ "$(plutil -extract CFBundleExecutable raw "$contents/Info.plist")" == "$app_name" ]]
test -x "$contents/MacOS/$app_name"
file "$contents/MacOS/$app_name" | grep -q "Mach-O"
test -d "$contents/Resources/$resource_bundle"
test -f "$contents/Resources/AppIcon.icns"
for lang in en zh-Hans; do
  test -f "$contents/Resources/$resource_bundle/$lang.lproj/Localizable.strings" \
    || test -f "$contents/Resources/$resource_bundle/Contents/Resources/$lang.lproj/Localizable.strings"
done
codesign --verify --strict --verbose=1 "$app"
codesign -dv "$app" 2>&1 | grep -E "^(Identifier|Signature)="

size_kb="$(du -sk "$app" | cut -f1)"
echo "[build-app] OK"
echo "[build-app] product: $app"
echo "[build-app] size: $(du -sh "$app" | cut -f1) (${size_kb} KB); executable $(du -h "$contents/MacOS/$app_name" | cut -f1)"
