#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
DIST_DIR="$ROOT_DIR/dist"
# Ad hoc for local development. A contributor can opt in to their own identity.
SIGN_IDENTITY="-"
if [[ $# -eq 2 && "$1" == "--identity" && -n "$2" ]]; then
  SIGN_IDENTITY="$2"
elif [[ $# -ne 0 ]]; then
  echo "Usage: bash scripts/build_app.sh [--identity <codesign identity>]" >&2
  exit 2
fi
APP_BUNDLE="${DIST_DIR}/Mouseaim.app"
APPEX_BUNDLE="${APP_BUNDLE}/Contents/PlugIns/FinderSync.appex"

if [[ -e "$APP_BUNDLE" || -L "$APP_BUNDLE" ]]; then
  echo "Move the existing dist/Mouseaim.app out of the way before rebuilding." >&2
  exit 1
fi
BUILD_DIR="$(mktemp -d "$(getconf DARWIN_USER_TEMP_DIR)mouseaim-build.XXXXXXXX")"
trap 'rm -rf "$BUILD_DIR"' EXIT
export CLANG_MODULE_CACHE_PATH="$BUILD_DIR/module-cache"
mkdir -p "$CLANG_MODULE_CACHE_PATH"
ARCH="$(uname -m)"
SDK_PATH="$(xcrun --show-sdk-path --sdk macosx)"
TARGET_TRIPLE="${ARCH}-apple-macosx14.0"

echo "==> [1/4] Building Mouseaim main executable (release, ${TARGET_TRIPLE})..."
cd "${ROOT_DIR}"
# Keep the deployment floor and linked SDK distinct. On this Xcode release the
# SwiftPM linker used the deployment floor for both, selecting legacy controls.
SDK_VERSION="$(xcrun --sdk macosx --show-sdk-version)"
SWIFT_FLAGS=(-swift-version 6 -parse-as-library -O -whole-module-optimization -sdk "$SDK_PATH" -target "$TARGET_TRIPLE")
xcrun swiftc "${SWIFT_FLAGS[@]}" -module-name MacMouseCore \
  -emit-module -emit-module-path "$BUILD_DIR/MacMouseCore.swiftmodule" \
  -emit-library -static Sources/MacMouseCore/*.swift -o "$BUILD_DIR/libMacMouseCore.a"
BIN_PATH="$BUILD_DIR/Mouseaim"
xcrun swiftc "${SWIFT_FLAGS[@]}" -module-name MacMouseApp \
  -I "$BUILD_DIR" -L "$BUILD_DIR" -lMacMouseCore \
  Sources/MacMouseApp/*.swift Sources/MacMouseApp/System/*.swift Sources/MacMouseApp/Views/*.swift \
  -o "$BIN_PATH"
linked_sdk="$(xcrun vtool -show-build "$BIN_PATH" | awk '$1=="sdk" {print $2}')"
min_os="$(xcrun vtool -show-build "$BIN_PATH" | awk '$1=="minos" {print $2}')"
if [[ "$min_os" != 14.0 || "$linked_sdk" != "$SDK_VERSION" || "${linked_sdk%%.*}" -lt 26 ]]; then
  echo "Expected macOS 14.0 deployment and current macOS SDK (26+). Got $min_os / $linked_sdk." >&2
  exit 1
fi
echo "==> Verified deployment target $min_os, linked SDK $linked_sdk"

echo "==> [2/4] Assembling dist/Mouseaim.app bundle..."
mkdir -p "${APP_BUNDLE}/Contents/MacOS" \
         "${APP_BUNDLE}/Contents/Resources" \
         "${APPEX_BUNDLE}/Contents/MacOS" \
         "${APPEX_BUNDLE}/Contents/Resources"

cp "${BIN_PATH}" "${APP_BUNDLE}/Contents/MacOS/Mouseaim"
cp "${ROOT_DIR}/Resources/App/Info.plist" "${APP_BUNDLE}/Contents/Info.plist"
printf 'APPL????' > "${APP_BUNDLE}/Contents/PkgInfo"

# Compile the layered icon for current macOS and the ICNS fallback for older Macs.
xcrun actool --platform macosx --target-device mac --minimum-deployment-target 14.0 \
  --app-icon Mouseaim --standalone-icon-behavior all \
  --output-partial-info-plist "$BUILD_DIR/IconInfo.plist" \
  --compile "$APP_BUNDLE/Contents/Resources" "$ROOT_DIR/Design/MouseaimIcon/Mouseaim.icon"
cp "$ROOT_DIR/Resources/App/MouseaimMenuTemplate.svg" "$APP_BUNDLE/Contents/Resources/"

echo "==> [3/4] Compiling embedded FinderSync.appex extension..."
xcrun swiftc \
  -O \
  -swift-version 6 \
  -parse-as-library \
  -application-extension \
  -sdk "${SDK_PATH}" \
  -target "${TARGET_TRIPLE}" \
  -module-name MacMouseFinderSyncExt \
  -framework FinderSync \
  -framework AppKit \
  -framework Foundation \
  -Xlinker -e -Xlinker _NSExtensionMain \
  "${ROOT_DIR}/Sources/MacMouseCore/FinderSyncShared.swift" \
  "${ROOT_DIR}/Sources/FinderSyncExtension/MacMouseFinderSync.swift" \
  -o "${APPEX_BUNDLE}/Contents/MacOS/FinderSync"

cp "${ROOT_DIR}/Resources/FinderSync/Info.plist" "${APPEX_BUNDLE}/Contents/Info.plist"
printf 'XPC!????' > "${APPEX_BUNDLE}/Contents/PkgInfo"

echo "==> [4/4] Signing (extension first, then host)..."
codesign --force --sign "$SIGN_IDENTITY" \
  --entitlements "${ROOT_DIR}/Resources/FinderSync/FinderSync.entitlements" \
  --options runtime \
  --timestamp=none \
  "${APPEX_BUNDLE}"

codesign --force --sign "$SIGN_IDENTITY" \
  --entitlements "${ROOT_DIR}/Resources/App/MacMouse.entitlements" \
  --options runtime \
  --timestamp=none \
  "${APP_BUNDLE}"

bash "$ROOT_DIR/scripts/verify_signing.sh" "$APP_BUNDLE"
echo "==> Build complete: ${APP_BUNDLE}"
