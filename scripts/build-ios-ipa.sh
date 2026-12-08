#!/bin/bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
DERIVED="${MOTONAV_DERIVED_DATA:-$(mktemp -d /tmp/MotoNavRelease.XXXXXX)}"
WDERIVED="${MOTONAV_WATCH_DERIVED_DATA:-$(mktemp -d /tmp/MotoNavWatch.XXXXXX)}"
OUT="$ROOT/output/ios"
mkdir -p "$OUT"
xcodebuild -workspace "$ROOT/ios/MotoNav.xcworkspace" -scheme MotoNav \
  -destination 'generic/platform=iOS' -configuration Release \
  -derivedDataPath "$DERIVED" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO DEVELOPMENT_TEAM= build
APP="$DERIVED/Build/Products/Release-iphoneos/MotoNav.app"
# Apple Watch 端：独立工程编译，产物塞进 MotoNav.app/Watch/，形成 companion 拓扑。
# 侧载工具（WatchBridge / isideload watch 分支）只认这个位置，并且要求宿主编译时就没被剥掉。
xcodebuild -project "$ROOT/ios/MotoNavWatch.xcodeproj" -scheme MotoNavWatch \
  -destination 'generic/platform=watchOS' -configuration Release \
  -derivedDataPath "$WDERIVED" CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO DEVELOPMENT_TEAM= build
WAPP="$WDERIVED/Build/Products/Release-watchos/MotoNavWatch.app"
if [[ ! -x "$WAPP/MotoNavWatch" ]]; then
  echo "Watch app not built at $WAPP" >&2
  exit 1
fi
VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/Info.plist")
# Full release id (may carry a suffix like 0.15.8-zelda40); the bundle's
# CFBundleShortVersionString stays purely numeric, so compare against the
# leading numeric part only.
RAW=$(tr -d '[:space:]' < "$ROOT/RELEASE_VERSION")
EXPECTED="${RAW%%-*}"
EXT_VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$APP/PlugIns/MotoNavShare.appex/Info.plist")
# 手表的版本号跟宿主对齐，省掉第五处要手改的版本。
BUILD_NO=$(/usr/libexec/PlistBuddy -c 'Print CFBundleVersion' "$APP/Info.plist")
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$WAPP/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $BUILD_NO" "$WAPP/Info.plist"
W_VERSION=$(/usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' "$WAPP/Info.plist")
if [[ "$VERSION" != "$EXPECTED" || "$EXT_VERSION" != "$EXPECTED" || "$W_VERSION" != "$EXPECTED" ]]; then
  echo "Version mismatch: expected=$EXPECTED app=$VERSION extension=$EXT_VERSION watch=$W_VERSION" >&2
  exit 1
fi
STAGE=$(mktemp -d /tmp/MotoNavPayload.XXXXXX)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/Payload"
ditto "$APP" "$STAGE/Payload/MotoNav.app"
mkdir -p "$STAGE/Payload/MotoNav.app/Watch"
ditto "$WAPP" "$STAGE/Payload/MotoNav.app/Watch/MotoNavWatch.app"
# Remove any local signing remnants; the recipient signs with their own account.
find "$STAGE" -name _CodeSignature -type d -prune -exec rm -rf {} +
find "$STAGE" -name embedded.mobileprovision -delete
# Plain build products can retain compiler source paths in debug symbol tables.
xcrun strip -S "$STAGE/Payload/MotoNav.app/MotoNav"
xcrun strip -S "$STAGE/Payload/MotoNav.app/PlugIns/MotoNavShare.appex/MotoNavShare"
xcrun strip -S "$STAGE/Payload/MotoNav.app/Watch/MotoNavWatch.app/MotoNavWatch"
# Live Activity widget 扩展（.159）：缺失说明 widget target 没编进去，直接失败更醒目。
WIDGET_BIN="$STAGE/Payload/MotoNav.app/PlugIns/MotoNavWidget.appex/MotoNavWidget"
if [[ ! -x "$WIDGET_BIN" ]]; then
  echo "Live Activity widget extension missing at $WIDGET_BIN" >&2
  exit 1
fi
xcrun strip -S "$WIDGET_BIN"
# Ad-hoc 占位签名写入 entitlements（含 HealthKit），供 WatchBridge / isideload 等能力感知侧载工具读取并申请对应 App ID 权限。
codesign --force --sign - "$STAGE/Payload/MotoNav.app/PlugIns/MotoNavShare.appex"
codesign --force --sign - "$STAGE/Payload/MotoNav.app/PlugIns/MotoNavWidget.appex"
codesign --force --sign - --entitlements "$ROOT/ios/MotoNavWatch/MotoNavWatch.entitlements" "$STAGE/Payload/MotoNav.app/Watch/MotoNavWatch.app"
codesign --force --sign - --entitlements "$ROOT/ios/MotoNav/MotoNav.entitlements" "$STAGE/Payload/MotoNav.app"
IPA="$OUT/MotoNav-$RAW-unsigned.ipa"
rm -f "$IPA"
(cd "$STAGE" && /usr/bin/zip -qry "$IPA" Payload)
(cd "$OUT" && shasum -a 256 "$(basename "$IPA")" > SHA256SUMS.txt)
echo "$IPA"
