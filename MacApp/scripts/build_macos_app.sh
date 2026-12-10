#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/../.." && pwd)"
APP_NAME="藍牙灰階照片標籤機"
EXEC_NAME="BluetoothGrayscaleLabelPrinter"
BUILD_DIR="${ROOT_DIR}/build"
APP_BUNDLE="${BUILD_DIR}/${APP_NAME}.app"
INFO_PLIST="${ROOT_DIR}/MacApp/Info.plist"
ICON_ICNS="${ROOT_DIR}/MacApp/Resources/AppIcon.icns"

mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources"

echo "[1/5] Compiling native arm64 macOS SwiftUI binary..."
xcrun --sdk macosx swiftc \
  -O \
  -target arm64-apple-macos13.0 \
  -framework AppKit \
  -framework PhotosUI \
  -framework SwiftUI \
  -framework CoreBluetooth \
  -framework CoreGraphics \
  -framework CoreImage \
  -framework CoreText \
  -framework Accelerate \
  -framework ImageIO \
  -framework UniformTypeIdentifiers \
  -o "${APP_BUNDLE}/Contents/MacOS/${EXEC_NAME}" \
  "${ROOT_DIR}/B1ProPhotoPrinter/Models/LabelPaperConfig.swift" \
  "${ROOT_DIR}/B1ProPhotoPrinter/Protocol/NiimbotPacket.swift" \
  "${ROOT_DIR}/B1ProPhotoPrinter/Protocol/NiimbotProtocolCodec.swift" \
  "${ROOT_DIR}/B1ProPhotoPrinter/Bluetooth/B1ProBluetoothTransport.swift" \
  "${ROOT_DIR}/B1ProPhotoPrinter/Imaging/PhotoPrintProcessor.swift" \
  "${ROOT_DIR}/B1ProPhotoPrinter/Imaging/MemoNoteRenderer.swift" \
  "${ROOT_DIR}/MacApp/MacSheets.swift" \
  "${ROOT_DIR}/MacApp/MacMainView.swift" \
  "${ROOT_DIR}/MacApp/MacAppMain.swift"

echo "[2/5] Staging Info.plist, PkgInfo, and AppIcon.icns..."
cp "${INFO_PLIST}" "${APP_BUNDLE}/Contents/Info.plist"
if [[ -n "${BUNDLE_ID:-}" ]]; then
  /usr/libexec/PlistBuddy -c "Set :CFBundleIdentifier ${BUNDLE_ID}" "${APP_BUNDLE}/Contents/Info.plist"
fi
printf "APPL????" > "${APP_BUNDLE}/Contents/PkgInfo"
cp "${ICON_ICNS}" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"

if [[ -n "${SIGN_IDENTITY:-}" ]]; then
  echo "[3/5] Signing with Developer ID Hardened Runtime..."
  xattr -cr "${APP_BUNDLE}"
  codesign --force --timestamp --options runtime --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}/Contents/MacOS/${EXEC_NAME}"
  codesign --force --timestamp --options runtime --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"
  codesign --verify --deep --strict --verbose=2 "${APP_BUNDLE}"
else
  echo "[3/5] SIGN_IDENTITY not set; skipping Developer ID code signing."
fi

if [[ -n "${NOTARY_PROFILE:-}" ]]; then
  echo "[4/5] Submitting to Apple Notarization service and stapling..."
  NOTARY_ZIP="/tmp/${EXEC_NAME}_notary.zip"
  rm -f "${NOTARY_ZIP}"
  ditto -c -k --keepParent "${APP_BUNDLE}" "${NOTARY_ZIP}"
  xcrun notarytool submit "${NOTARY_ZIP}" --keychain-profile "${NOTARY_PROFILE}" --wait
  xcrun stapler staple "${APP_BUNDLE}"
  xcrun stapler validate "${APP_BUNDLE}"
  spctl --assess --type execute -vv "${APP_BUNDLE}"
  rm -f "${NOTARY_ZIP}"
else
  echo "[4/5] NOTARY_PROFILE not set; skipping Apple Notarization."
fi

if [[ "${DEPLOY_DESKTOP:-0}" == "1" ]]; then
  echo "[5/5] Deploying to Desktop..."
  DESKTOP_APP="${HOME}/Desktop/${APP_NAME}.app"
  rm -rf "${DESKTOP_APP}"
  ditto "${APP_BUNDLE}" "${DESKTOP_APP}"
  xattr -dr com.apple.quarantine "${DESKTOP_APP}" 2>/dev/null || true
  touch "${DESKTOP_APP}"
  echo "Deployed: ${DESKTOP_APP}"
else
  echo "[5/5] Build ready at: ${APP_BUNDLE}"
fi
