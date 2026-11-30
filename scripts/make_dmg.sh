#!/bin/bash
# Build dist/MinaMouse.app (via build_app.sh) and pack it into a drag-to-install DMG:
#   dist/MinaMouse-<version>.dmg, containing MinaMouse.app and a link to /Applications.
# Nothing is installed and nothing outside the project is written, except the
# temporary mount that hdiutil uses while verifying the image.
set -euo pipefail

cd "$(cd "$(dirname "$0")" && pwd)/.."

scratch=".build/m4_release"
if [[ $# -gt 0 ]]; then
  echo "用法: scripts/make_dmg.sh" >&2
  exit 1
fi

step="准备"
on_error() {
  local status=$?
  echo "失败: ${step}" >&2
  exit "$status"
}
trap on_error ERR

step="组装 dist/MinaMouse.app（scripts/build_app.sh）"
scripts/build_app.sh --scratch-path "$scratch"

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' dist/MinaMouse.app/Contents/Info.plist)"
dmg="dist/MinaMouse-${version}.dmg"

step="准备 DMG 内容"
staging=".build/dmg_staging"
rm -rf "$staging"
mkdir -p "$staging"
ditto dist/MinaMouse.app "$staging/MinaMouse.app"
ln -s /Applications "$staging/Applications"

step="生成 ${dmg}"
rm -f "$dmg"
hdiutil create \
  -volname "MinaMouse ${version}" \
  -srcfolder "$staging" \
  -fs HFS+ \
  -format UDZO \
  -imagekey zlib-level=9 \
  -ov \
  "$dmg"

step="校验 DMG"
hdiutil verify "$dmg"

step="检查 DMG 里的 app 签名"
mount_point="$(mktemp -d .build/dmg_mount.XXXXXX)"
hdiutil attach "$dmg" -readonly -nobrowse -noautoopen -mountpoint "$mount_point" >/dev/null
detach() { hdiutil detach "$mount_point" -quiet || true; rmdir "$mount_point" 2>/dev/null || true; }
trap 'detach; on_error' ERR
codesign --verify --strict --verbose=2 "$mount_point/MinaMouse.app"
ls -l "$mount_point"
detach
trap on_error ERR

rm -rf "$staging"
shasum -a 256 "$dmg"
echo "完成: ${dmg}"
