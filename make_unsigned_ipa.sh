#!/usr/bin/env bash
# 在 macOS 上出一份未签名 IPA：Sideloadly / AltStore / Xcode 手工签名都能直接用。
# 用法：./make_unsigned_ipa.sh [输出名.ipa]
set -euo pipefail
cd "$(dirname "$0")"

if ! command -v xcodebuild >/dev/null 2>&1; then
  echo "需要 macOS + Xcode（xcodebuild 未找到）。" >&2
  exit 1
fi

APP_NAME="CloudInventory"
OUT_NAME="${1:-云端库存-1.0.0-unsigned.ipa}"
DERIVED="build"
PRODUCT="$DERIVED/Build/Products/Release-iphoneos/$APP_NAME.app"

rm -rf "$DERIVED"
xcodebuild \
  -project "$APP_NAME.xcodeproj" \
  -scheme "$APP_NAME" \
  -configuration Release \
  -sdk iphoneos \
  -derivedDataPath "$DERIVED" \
  CODE_SIGNING_ALLOWED=NO \
  CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_IDENTITY="" \
  build

if [ ! -d "$PRODUCT" ]; then
  echo "构建产物不存在：$PRODUCT" >&2
  exit 1
fi

rm -rf "$DERIVED/ipa"
mkdir -p "$DERIVED/ipa/Payload"
cp -R "$PRODUCT" "$DERIVED/ipa/Payload/"

# 未签名 IPA 必须打平 Payload 目录后 zip
(cd "$DERIVED/ipa" && zip -qry "../$OUT_NAME" Payload)
echo "已生成：$DERIVED/$OUT_NAME"
echo "把它交给 Sideloadly（或用 Xcode 的 Devices 窗口）签名安装即可。"
