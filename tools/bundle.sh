#!/bin/bash
# Builds Bloodliner.app in the repo root. With --install, also copies it to /Applications.
set -euo pipefail

# The oldest macOS the UI kit supports. The binary and Info.plist both have to say so.
oldest_macos=15.0

stop() { echo "bundle: $*" >&2; exit 1; }

install=no
case "${1:-}" in
    "") ;;
    --install) install=yes ;;
    -h|--help) echo "usage: tools/bundle.sh [--install]"; exit 0 ;;
    *) stop "I don't know \"$1\". Usage: tools/bundle.sh [--install]" ;;
esac
[ $# -le 1 ] || stop "too many arguments. Usage: tools/bundle.sh [--install]"

cd "$(dirname "${BASH_SOURCE[0]}")/.."
root=$PWD

[ "$(uname -s)" = Darwin ] || stop "this only works on a Mac."
PATH="$PATH:$HOME/.blood/bin"
command -v blood >/dev/null || stop "blood is missing. Install it from https://blood-lang.org, then run this again."
xcode-select -p >/dev/null 2>&1 || stop "Xcode's command line tools are missing. Run: xcode-select --install"
for tool in sips iconutil plutil codesign ditto; do
    command -v "$tool" >/dev/null || stop "$tool is missing. It normally comes with macOS."
done

version=$(sed -n 's/^ *version: *"\([^"]*\)".*/\1/p' package.blood | head -n 1)
[[ "$version" =~ ^[0-9]+(\.[0-9]+){0,2}$ ]] || stop "package.blood needs a version like 1.2.3, but has \"$version\"."

mkdir -p out
# Everything is put together here first, so a failed build leaves the last good app alone.
work=$(mktemp -d "$root/out/bundle.XXXXXX")
incoming=
trap 'rm -rf "$work" ${incoming:+"$incoming"}' EXIT

app=$work/Bloodliner.app
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

echo "Building Bloodliner $version"
MACOSX_DEPLOYMENT_TARGET=$oldest_macos blood build --release -o "$app/Contents/MacOS/Bloodliner" ||
    stop "the build failed, so there's no new app."

# The icon is kept between runs, and drawn again when the picture or this script changes.
icon=out/Bloodliner.icns
if [ ! -s "$icon" ] || [ assets/icon.svg -nt "$icon" ] || [ tools/bundle.sh -nt "$icon" ]; then
    echo "Drawing the icon"
    set=$work/Bloodliner.iconset
    mkdir "$set"
    sips -s format png assets/icon.svg --out "$work/icon.png" >/dev/null || stop "sips couldn't draw assets/icon.svg."
    [ -s "$work/icon.png" ] || stop "sips couldn't draw assets/icon.svg."
    for size in 16 32 128 256 512; do
        sips -z $size $size "$work/icon.png" --out "$set/icon_${size}x${size}.png" >/dev/null
        sips -z $((size * 2)) $((size * 2)) "$work/icon.png" --out "$set/icon_${size}x${size}@2x.png" >/dev/null
    done
    iconutil -c icns "$set" -o "$work/Bloodliner.icns" || stop "iconutil couldn't make the icon."
    mv "$work/Bloodliner.icns" "$icon"
fi
cp "$icon" "$app/Contents/Resources/Bloodliner.icns"

cat > "$app/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key><string>en</string>
    <key>CFBundleDisplayName</key><string>Bloodliner</string>
    <key>CFBundleExecutable</key><string>Bloodliner</string>
    <key>CFBundleIconFile</key><string>Bloodliner</string>
    <key>CFBundleIdentifier</key><string>com.saiashirwad.bloodliner</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundleName</key><string>Bloodliner</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>$version</string>
    <key>CFBundleSupportedPlatforms</key><array><string>MacOSX</string></array>
    <key>CFBundleVersion</key><string>$version</string>
    <key>LSApplicationCategoryType</key><string>public.app-category.productivity</string>
    <key>LSMinimumSystemVersion</key><string>$oldest_macos</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
EOF
plutil -lint -s "$app/Contents/Info.plist" || stop "Info.plist came out wrong."

codesign --force --sign - "$app" 2>"$work/codesign.log" || stop "signing failed: $(cat "$work/codesign.log")"
codesign --verify --deep --strict "$app" || stop "the signature doesn't check out."

rm -rf "$root/Bloodliner.app"
mv "$app" "$root/Bloodliner.app"
echo "Made $root/Bloodliner.app"

if [ $install = yes ]; then
    applications=/Applications
    # Copied in full before the old one goes, so there's always a working app.
    incoming=$(mktemp -d "$applications/.Bloodliner.XXXXXX") || stop "I can't write to $applications."
    ditto "$root/Bloodliner.app" "$incoming/Bloodliner.app" || stop "copying to $applications failed."
    rm -rf "$applications/Bloodliner.app"
    mv "$incoming/Bloodliner.app" "$applications/Bloodliner.app"
    echo "Installed $applications/Bloodliner.app. If Bloodliner is open, quit it and open it again."
fi
