#!/bin/bash
set -euo pipefail

APP_BUNDLE="${1:?Usage: create-dmg.sh <app.app> <output.dmg> [volume-name] [version]}"
OUTPUT_DMG="${2:?Usage: create-dmg.sh <app.app> <output.dmg> [volume-name] [version]}"
VOLUME_NAME="${3:-Stenografista}"
DMG_VERSION="${4:-v1.0}"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
BACKGROUND_PNG=".build/dmg-background.png"
DMG_RW=".build/dmg-rw.dmg"

WIN_W=660
WIN_H=440

ICON_SIZE=100
APP_X=165
APP_Y=200
APPS_X=495
APPS_Y=200

BG_SCRIPT="${SCRIPT_DIR}/generate-dmg-background.swift"
if [ ! -f "${BACKGROUND_PNG}" ] || [ "${BG_SCRIPT}" -nt "${BACKGROUND_PNG}" ] || [ "${DMG_VERSION}" != "v1.0" ]; then
    echo "==> Generating DMG background (${DMG_VERSION})..."
    swift "${BG_SCRIPT}" "${BACKGROUND_PNG}" ${WIN_W} ${WIN_H} "${DMG_VERSION}"
else
    echo "==> DMG background cached"
fi

echo "==> Creating read-write DMG..."
rm -f "${DMG_RW}" "${OUTPUT_DMG}"
hdiutil create -size 100m \
    -volname "${VOLUME_NAME}" \
    -fs HFS+ \
    "${DMG_RW}"

echo "==> Mounting..."
MOUNT_OUTPUT=$(hdiutil attach "${DMG_RW}" -readwrite -noverify -noautoopen)
DEVICE=$(echo "${MOUNT_OUTPUT}" | grep 'Apple_HFS' | head -1 | awk '{print $1}')
MOUNT_POINT=$(echo "${MOUNT_OUTPUT}" | grep 'Apple_HFS' | head -1 | sed 's|.*\(/Volumes/.*\)|\1|' | sed 's/[[:space:]]*$//')

if [ -z "${MOUNT_POINT}" ] || [ ! -d "${MOUNT_POINT}" ]; then
    echo "Error: Could not determine mount point"
    echo "Mount output: ${MOUNT_OUTPUT}"
    exit 1
fi
echo "    Mounted at: ${MOUNT_POINT}"

echo "==> Copying app bundle..."
cp -R "${APP_BUNDLE}" "${MOUNT_POINT}/"
ln -s /Applications "${MOUNT_POINT}/Applications"

echo "==> Installing background image..."
mkdir -p "${MOUNT_POINT}/.background"
cp "${BACKGROUND_PNG}" "${MOUNT_POINT}/.background/background.png"

echo "==> Configuring Finder window layout..."
APP_BASENAME="$(basename "${APP_BUNDLE}")"
ACTUAL_VOLUME_NAME="$(basename "${MOUNT_POINT}")"

osascript <<APPLESCRIPT
tell application "Finder"
    tell disk "${ACTUAL_VOLUME_NAME}"
        open
        delay 1

        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 200, $((200 + WIN_W)), $((200 + WIN_H))}

        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to ${ICON_SIZE}
        set text size of viewOptions to 13
        set background picture of viewOptions to file ".background:background.png"

        set position of item "${APP_BASENAME}" of container window to {${APP_X}, ${APP_Y}}
        set position of item "Applications" of container window to {${APPS_X}, ${APPS_Y}}

        close
        open
        delay 1
        close
    end tell
end tell
APPLESCRIPT

sync
sleep 1

echo "==> Unmounting..."
hdiutil detach "${DEVICE}" -quiet || hdiutil detach "${DEVICE}" -force

echo "==> Converting to compressed DMG..."
hdiutil convert "${DMG_RW}" \
    -format UDZO \
    -imagekey zlib-level=9 \
    -o "${OUTPUT_DMG}"

rm -f "${DMG_RW}"

echo ""
echo "=== Created: ${OUTPUT_DMG} ==="
SIZE=$(du -h "${OUTPUT_DMG}" | cut -f1)
echo "    Size: ${SIZE}"
echo ""
