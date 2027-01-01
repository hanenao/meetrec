#!/usr/bin/env bash
set -euo pipefail

APP_NAME="${1:-MeetRec}"
VERSION="${2:-0.1.0}"
BUILD_DIR="${3:-build}"
DIST_DIR="${4:-dist}"

APP_BUNDLE="${BUILD_DIR}/${APP_NAME}.app"
DMG_STAGING="${BUILD_DIR}/dmg-staging"
DMG_PATH="${DIST_DIR}/${APP_NAME}-${VERSION}-arm64.dmg"

if [[ ! -d "${APP_BUNDLE}" ]]; then
    echo "Error: ${APP_BUNDLE} not found. Run 'make bundle-release' first." >&2
    exit 1
fi

mkdir -p "${DIST_DIR}"
rm -rf "${DMG_STAGING}" "${DMG_PATH}"
mkdir -p "${DMG_STAGING}"

cp -R "${APP_BUNDLE}" "${DMG_STAGING}/"
ln -s /Applications "${DMG_STAGING}/Applications"

hdiutil create \
    -volname "${APP_NAME}" \
    -srcfolder "${DMG_STAGING}" \
    -ov \
    -format UDZO \
    "${DMG_PATH}"

rm -rf "${DMG_STAGING}"
echo "Created DMG: ${DMG_PATH}"
ls -lh "${DMG_PATH}"
