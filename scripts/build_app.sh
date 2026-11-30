#!/bin/bash
# Assemble dist/MinaMouse.app. Pass --install to copy it to /Applications.
set -euo pipefail

cd "$(cd "$(dirname "$0")" && pwd)/.."

scratch=".build/m4_release"
install=0

while [[ $# -gt 0 ]]; do
  case "$1" in
    --scratch-path)
      if [[ $# -lt 2 ]]; then
        echo "失败: --scratch-path 需要一个目录" >&2
        exit 1
      fi
      scratch="$2"
      shift 2
      ;;
    --install)
      install=1
      shift
      ;;
    *)
      echo "失败: 未知参数 $1" >&2
      exit 1
      ;;
  esac
done

step="准备"
on_error() {
  local status=$?
  echo "失败: ${step}" >&2
  exit "$status"
}
trap on_error ERR

step="编译 release（swift build -c release）"
swift build -c release --scratch-path "$scratch" --product MinaMouse
bin_dir="$(swift build -c release --scratch-path "$scratch" --product MinaMouse --show-bin-path)"
binary="${bin_dir}/MinaMouse"
if [[ ! -f "$binary" ]]; then
  echo "失败: 找不到可执行文件 ${binary}" >&2
  exit 1
fi

step="生成图标"
icon_dir="${scratch}/icon"
rm -rf "$icon_dir"
mkdir -p "$icon_dir"
swift scripts/make_icon.swift "$icon_dir"
if [[ ! -f "${icon_dir}/AppIcon.icns" ]]; then
  echo "失败: 找不到 ${icon_dir}/AppIcon.icns" >&2
  exit 1
fi

step="组装 dist/MinaMouse.app"
rm -rf dist/MinaMouse.app
mkdir -p dist/MinaMouse.app/Contents/MacOS dist/MinaMouse.app/Contents/Resources
cp "$binary" dist/MinaMouse.app/Contents/MacOS/MinaMouse
chmod +x dist/MinaMouse.app/Contents/MacOS/MinaMouse
cp Resources/Info.plist dist/MinaMouse.app/Contents/Info.plist
cp "${icon_dir}/AppIcon.icns" dist/MinaMouse.app/Contents/Resources/AppIcon.icns

step="检查 Info.plist（plutil -lint）"
plutil -lint dist/MinaMouse.app/Contents/Info.plist

step="ad-hoc 签名"
codesign --force --sign - --timestamp=none dist/MinaMouse.app

step="校验签名"
codesign --verify --strict --verbose=2 dist/MinaMouse.app

if [[ "$install" -eq 1 ]]; then
  step="安装到 /Applications/MinaMouse.app"
  rm -rf /Applications/MinaMouse.app
  ditto dist/MinaMouse.app /Applications/MinaMouse.app
fi

echo "完成: dist/MinaMouse.app"
if [[ "$install" -eq 1 ]]; then
  echo "已安装: /Applications/MinaMouse.app"
fi
