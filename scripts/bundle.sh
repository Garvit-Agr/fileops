#!/bin/zsh
# Builds a release FileOps.app in build/ and ad-hoc signs it. The app and its ffmpeg helper are
# sandboxed with no network entitlement; only the two update XPC services reach the network
# (UpdateCheck: sandboxed, reads release pages; Updater: unsandboxed, runs the upgrade script).
#
# FILEOPS_HOMEBREW=1 (set by the Homebrew formula) builds without both update services: Homebrew
# updates the app (`brew upgrade fileops`), so the installed app has no network part at all.
set -euo pipefail
cd "${0:A:h}/.."
ROOT=$PWD
APP=build/FileOps.app
BREW=${FILEOPS_HOMEBREW:-}
SWIFT=(swift build -c release --arch arm64)
[[ -n $BREW ]] && SWIFT+=(--disable-sandbox)   # SwiftPM's own sandbox can't nest inside Homebrew's

$SWIFT --product FileOps
[[ -n $BREW ]] || { $SWIFT --product UpdateCheck; $SWIFT --product Updater; }
BIN=$($SWIFT --show-bin-path)

rm -rf -- "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Licenses" "$APP/Contents/Helpers"
cp "$BIN/FileOps" "$APP/Contents/MacOS/FileOps"
strip -x "$APP/Contents/MacOS/FileOps"
cp Resources/Info.plist "$APP/Contents/Info.plist"
printf 'APPL????' > "$APP/Contents/PkgInfo"

# Icon (regenerated only when missing).
if [[ ! -f build/AppIcon.icns ]]; then
  swift scripts/make_icon.swift build/AppIcon.iconset >/dev/null
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Bundled helpers and their licences (built by scripts/build_vendor.sh). Refuse to build an app
# without ffmpeg: audio/video and WebP would silently disappear.
if [[ ! -x vendor/out/bin/ffmpeg ]]; then
  echo "error: vendor/out/bin/ffmpeg is missing. Run scripts/build_vendor.sh first (needs: brew install pkgconf)." >&2
  exit 1
fi
cp vendor/out/bin/ffmpeg "$APP/Contents/Helpers/ffmpeg"
codesign --force --sign - --options runtime --entitlements Resources/Helper.entitlements "$APP/Contents/Helpers/ffmpeg"
if [[ -d vendor/licenses ]]; then cp -R vendor/licenses/ "$APP/Contents/Resources/Licenses/"; fi

if [[ -n $BREW ]]; then
  /usr/libexec/PlistBuddy -c "Add :FileOpsInstalledWith string Homebrew" "$APP/Contents/Info.plist"
else
# Update-check XPC service (Check for Updates…): its own sandbox, network.client, no file access.
XPC="$APP/Contents/XPCServices/local.fileops.FileOps.UpdateCheck.xpc"
mkdir -p "$XPC/Contents/MacOS" "$XPC/Contents/Resources"
cp "$BIN/UpdateCheck" "$XPC/Contents/MacOS/UpdateCheck"; strip -x "$XPC/Contents/MacOS/UpdateCheck"
cp Resources/UpdateCheck-Info.plist "$XPC/Contents/Info.plist"
cp scripts/vendor-packages.txt "$XPC/Contents/Resources/"
codesign --force --sign - --options runtime --entitlements Resources/UpdateCheck.entitlements "$XPC"

# Updater XPC service: not sandboxed; runs scripts/check_updates.sh from this project folder.
UPD="$APP/Contents/XPCServices/local.fileops.FileOps.Updater.xpc"
mkdir -p "$UPD/Contents/MacOS"
cp "$BIN/Updater" "$UPD/Contents/MacOS/Updater"; strip -x "$UPD/Contents/MacOS/Updater"
cp Resources/Updater-Info.plist "$UPD/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Add :FileOpsProjectDir string $ROOT" "$UPD/Contents/Info.plist"
codesign --force --sign - --options runtime --entitlements Resources/Updater.entitlements "$UPD"
fi

codesign --force --sign - --options runtime --entitlements Resources/FileOps.entitlements "$APP"
codesign --verify --strict "$APP"
# The compile cache (several hundred MB) is not kept; FILEOPS_KEEP_BUILD=1 keeps it for a following step.
[[ -n ${FILEOPS_KEEP_BUILD:-} ]] || rm -rf -- .build
du -sh "$APP"
