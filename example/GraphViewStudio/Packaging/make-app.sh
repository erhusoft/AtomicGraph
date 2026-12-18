#!/bin/zsh
# Builds "GraphView Studio.app" and a zip to share it.
#
#   Packaging/make-app.sh                 universal (Apple Silicon + Intel), ad-hoc signature
#   ARCH=native Packaging/make-app.sh     this Mac's architecture only (faster)
#   VERSION=1.1 Packaging/make-app.sh     version shown in Finder and About
#   SIGN_IDENTITY="Developer ID Application: …" Packaging/make-app.sh   sign with a certificate
#
# Output: dist/GraphView Studio.app and dist/GraphView-Studio-<version>.zip
set -euo pipefail

here="${0:A:h}"
package="${here:h}"
dist="$package/dist"
name="GraphView Studio"
version="${VERSION:-1.0}"
build_number="$(date +%Y%m%d%H%M)"
bundle_id="${BUNDLE_ID:-com.erhusoft.GraphViewStudio}"
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"

arch_flags=()
if [[ "${ARCH:-universal}" == "universal" ]]; then
    arch_flags=(--arch arm64 --arch x86_64)
fi

echo "==> Building $name (release, ${ARCH:-universal})"
cd "$package"
xcrun swift build -c release "${arch_flags[@]}" --product "$name"
bin_dir="$(xcrun swift build -c release "${arch_flags[@]}" --show-bin-path)"
executable="$bin_dir/$name"
[[ -x "$executable" ]] || { echo "error: no executable at $executable" >&2; exit 1; }

echo "==> Drawing the icon"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
xcrun swift "$here/MakeIcon.swift" "$work/AppIcon.iconset"
iconutil -c icns "$work/AppIcon.iconset" -o "$work/AppIcon.icns"

echo "==> Assembling the bundle"
app="$dist/$name.app"
mkdir -p "$dist"
# Replaces the bundle this script built before.
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$executable" "$app/Contents/MacOS/$name"
cp "$work/AppIcon.icns" "$app/Contents/Resources/AppIcon.icns"
printf 'APPL????' > "$app/Contents/PkgInfo"
cat > "$app/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleDisplayName</key><string>$name</string>
    <key>CFBundleExecutable</key><string>$name</string>
    <key>CFBundleIconFile</key><string>AppIcon</string>
    <key>CFBundleIdentifier</key><string>$bundle_id</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>$name</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleVersion</key><string>$build_number</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.developer-tools</string>
    <key>LSMinimumSystemVersion</key><string>14.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
    <key>NSSupportsAutomaticGraphicsSwitching</key><true/>
</dict>
</plist>
PLIST
plutil -lint "$app/Contents/Info.plist" >/dev/null

echo "==> Signing"
if [[ -n "${SIGN_IDENTITY:-}" ]]; then
    codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$app"
else
    codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"

echo "==> Zipping"
zip="$dist/GraphView-Studio-$version.zip"
rm -f "$zip"
ditto -c -k --sequesterRsrc --keepParent "$app" "$zip"

echo
echo "App: $app"
echo "Zip: $zip"
lipo -archs "$app/Contents/MacOS/$name" | sed 's/^/Architectures: /'
