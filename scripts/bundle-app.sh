#!/usr/bin/env bash
set -euo pipefail

APP_NAME="${1:-MeetRec}"
CONFIG="${2:-debug}"
OUT_DIR="${3:-build}"
SIGN_IDENTITY="${4:--}"

BIN_DIR="$(swift build -c "${CONFIG}" --show-bin-path)"
EXEC_PATH="${BIN_DIR}/${APP_NAME}"
APP_BUNDLE="${OUT_DIR}/${APP_NAME}.app"
CONTENTS_DIR="${APP_BUNDLE}/Contents"
MACOS_DIR="${CONTENTS_DIR}/MacOS"
RESOURCES_DIR="${CONTENTS_DIR}/Resources"

if [[ ! -f "${EXEC_PATH}" ]]; then
    echo "Error: executable not found at ${EXEC_PATH}" >&2
    exit 1
fi

rm -rf "${APP_BUNDLE}"
mkdir -p "${MACOS_DIR}" "${RESOURCES_DIR}"

cp "${EXEC_PATH}" "${MACOS_DIR}/${APP_NAME}"
cp "Resources/Info.plist" "${CONTENTS_DIR}/Info.plist"
if [[ -f "Resources/AppIcon.icns" ]]; then
    cp "Resources/AppIcon.icns" "${RESOURCES_DIR}/AppIcon.icns"
fi

# Copy SwiftPM resource bundles if any exist
for bundle in "${BIN_DIR}"/*.bundle; do
    if [[ -d "${bundle}" ]]; then
        cp -R "${bundle}" "${RESOURCES_DIR}/"
    fi
done

chmod +x "${MACOS_DIR}/${APP_NAME}"

# Ad-hoc or Developer ID signing so TCC permissions (microphone / audio capture) work
codesign --force --deep --sign "${SIGN_IDENTITY}" "${APP_BUNDLE}"

echo "Bundled: ${APP_BUNDLE}"
