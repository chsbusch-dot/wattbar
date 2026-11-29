#!/usr/bin/env bash
# Builds main.swift into /Applications/WattBar.app (menu bar app, bolt icon) and launches it.
# --check compiles only (the gate), no install.
set -euo pipefail

HERE="$(cd "$(dirname "$0")" && pwd)"
APP="/Applications/WattBar.app"
WORK="$(mktemp -d)"
trap 'rm -rf "${WORK}"' EXIT

echo "compiling"
swiftc -O -warnings-as-errors -o "${WORK}/WattBar" "${HERE}/main.swift"
if [[ "${1:-}" == "--check" ]]; then
  echo "ok: compiles clean"
  exit 0
fi

echo "drawing icon"
swift "${HERE}/icon.swift" "${WORK}/icon.png"
mkdir -p "${WORK}/AppIcon.iconset"
for s in 16 32 128 256 512; do
  sips -z "${s}" "${s}" "${WORK}/icon.png" --out "${WORK}/AppIcon.iconset/icon_${s}x${s}.png" > /dev/null
  sips -z "$((s * 2))" "$((s * 2))" "${WORK}/icon.png" --out "${WORK}/AppIcon.iconset/icon_${s}x${s}@2x.png" > /dev/null
done
iconutil -c icns "${WORK}/AppIcon.iconset" -o "${WORK}/AppIcon.icns"

echo "installing ${APP}"
killall WattBar 2> /dev/null || true
rm -rf "${APP}"
mkdir -p "${APP}/Contents/MacOS" "${APP}/Contents/Resources"
cp "${WORK}/WattBar" "${APP}/Contents/MacOS/WattBar"
cp "${WORK}/AppIcon.icns" "${APP}/Contents/Resources/AppIcon.icns"
cp "${HERE}/Info.plist" "${APP}/Contents/Info.plist"
codesign --force --sign - "${APP}" > /dev/null 2>&1
touch "${APP}"

open "${APP}"
echo "done: WattBar is in the menu bar"
