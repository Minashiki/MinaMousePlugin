#!/bin/bash
# Remove MinaMouse and the files it can leave behind.
# --dry-run prints every step and does not change anything.
set -euo pipefail

dry_run=0
if [[ $# -eq 1 && "${1}" == "--dry-run" ]]; then
  dry_run=1
elif [[ $# -gt 0 ]]; then
  echo "用法: scripts/uninstall.sh [--dry-run]" >&2
  exit 1
fi

root="$(cd "$(dirname "$0")/.." && pwd)"
bundle_id="local.minamouse.MinaMouse"
legacy_domain="MinaMouse"
app_path="/Applications/MinaMouse.app"
dist_app="${root}/dist/MinaMouse.app"
lsregister="/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/LaunchServices.framework/Versions/A/Support/lsregister"
prefs_bundle="${HOME}/Library/Preferences/${bundle_id}.plist"
prefs_legacy="${HOME}/Library/Preferences/${legacy_domain}.plist"
state_bundle="${HOME}/Library/Saved Application State/${bundle_id}.savedState"
state_legacy="${HOME}/Library/Saved Application State/${legacy_domain}.savedState"
cache_path="${HOME}/Library/Caches/${bundle_id}"
http_path="${HOME}/Library/HTTPStorages/${bundle_id}"
support_path="${HOME}/Library/Application Support/MinaMouse"
status=0

note() {
  printf '%s\n' "$*"
}

# A failed delete is recorded and the script continues. `set -e` stays on;
# the `if` is what keeps this one command from aborting the script.
remove_path() {
  local path="$1"
  local mode="$2"
  if [[ "$mode" == "file" ]]; then
    rm -f "$path"
  else
    rm -rf "$path"
  fi
}

note "1. 退出正在运行的 MinaMouse"
note "   命令: osascript -e 'quit app id \"${bundle_id}\"'"
note "   最多等待 5 秒；若仍在运行: pkill -x MinaMouse"
if [[ "$dry_run" -eq 0 ]]; then
  if pgrep -x MinaMouse >/dev/null 2>&1; then
    osascript -e "quit app id \"${bundle_id}\"" || true
    still=1
    for _ in 1 2 3 4 5; do
      if ! pgrep -x MinaMouse >/dev/null 2>&1; then
        still=0
        break
      fi
      sleep 1
    done
    if [[ "$still" -eq 1 ]]; then
      pkill -x MinaMouse || true
      note "   结果: 已发送 pkill -x MinaMouse"
    else
      note "   结果: 已退出"
    fi
  else
    note "   结果: 未在运行"
  fi
else
  note "   结果: dry-run，未执行"
fi

note "2. 注销开机启动"
note "   若存在则运行: ${app_path}/Contents/MacOS/MinaMouse --unregister-login-item"
if [[ "$dry_run" -eq 0 ]]; then
  if [[ -d "$app_path" ]]; then
    set +e
    "$app_path/Contents/MacOS/MinaMouse" --unregister-login-item
    code=$?
    set -e
    note "   结果: 退出码 ${code}"
    if [[ "$code" -ne 0 ]]; then
      status=1
      note "   请到『系统设置 → 通用 → 登录项』手动移除 MinaMouse"
    fi
  else
    note "   结果: ${app_path} 不存在，跳过"
  fi
else
  note "   结果: dry-run，未执行"
fi

note "3. 从 LaunchServices 注销"
note "   命令: ${lsregister} -u ${app_path}"
note "   若存在则同样注销: ${dist_app}"
if [[ "$dry_run" -eq 0 ]]; then
  if [[ -d "$app_path" ]]; then
    set +e
    "$lsregister" -u "$app_path"
    code=$?
    set -e
    note "   结果: ${app_path} 退出码 ${code}"
  else
    note "   结果: ${app_path} 不存在，跳过"
  fi
  if [[ -d "$dist_app" ]]; then
    set +e
    "$lsregister" -u "$dist_app"
    code=$?
    set -e
    note "   结果: ${dist_app} 退出码 ${code}"
  else
    note "   结果: ${dist_app} 不存在，跳过"
  fi
else
  note "   结果: dry-run，未执行"
fi

note "4. 删除 ${app_path}"
if [[ "$dry_run" -eq 0 ]]; then
  if [[ -d "$app_path" || -L "$app_path" ]]; then
    if remove_path "$app_path" dir; then
      note "   结果: 已删除"
    else
      note "   删除失败 ${app_path}"
      status=1
    fi
  else
    note "   结果: 不存在，跳过"
  fi
else
  note "   结果: dry-run，未执行"
fi

note "5. 删除偏好设置"
note "   命令: defaults delete ${bundle_id}"
note "   命令: rm -f ${prefs_bundle}"
note "   命令: defaults delete ${legacy_domain}"
note "   命令: rm -f ${prefs_legacy}"
if [[ "$dry_run" -eq 0 ]]; then
  defaults delete "$bundle_id" >/dev/null 2>&1 || true
  if remove_path "$prefs_bundle" file; then
    :
  else
    note "   删除失败 ${prefs_bundle}"
    status=1
  fi
  defaults delete "$legacy_domain" >/dev/null 2>&1 || true
  if remove_path "$prefs_legacy" file; then
    :
  else
    note "   删除失败 ${prefs_legacy}"
    status=1
  fi
  note "   结果: 已处理 ${bundle_id} 和 ${legacy_domain}"
else
  note "   结果: dry-run，未执行"
fi

note "6. 删除 Saved Application State"
note "   命令: rm -rf ${state_bundle}"
note "   命令: rm -rf ${state_legacy}"
if [[ "$dry_run" -eq 0 ]]; then
  for path in "$state_bundle" "$state_legacy"; do
    if remove_path "$path" dir; then
      :
    else
      note "   删除失败 ${path}"
      status=1
    fi
  done
  note "   结果: 已处理"
else
  note "   结果: dry-run，未执行"
fi

note "7. 等待 20 秒后复查偏好设置和 Saved Application State，若再现则补删"
note "   复查: ${prefs_bundle}"
note "   复查: ${prefs_legacy}"
note "   复查: ${state_bundle}"
note "   复查: ${state_legacy}"
note "   plist 再现时先 defaults delete 对应域，再 rm -f，然后打印补删"
if [[ "$dry_run" -eq 0 ]]; then
  sleep 20
  redelete_plist() {
    local domain="$1"
    local path="$2"
    if [[ -e "$path" || -L "$path" ]]; then
      defaults delete "$domain" >/dev/null 2>&1 || true
      if remove_path "$path" file; then
        note "   补删 ${path}"
      else
        note "   删除失败 ${path}"
        status=1
      fi
    fi
  }
  redelete_dir() {
    local path="$1"
    if [[ -e "$path" || -L "$path" ]]; then
      if remove_path "$path" dir; then
        note "   补删 ${path}"
      else
        note "   删除失败 ${path}"
        status=1
      fi
    fi
  }
  redelete_plist "$bundle_id" "$prefs_bundle"
  redelete_plist "$legacy_domain" "$prefs_legacy"
  redelete_dir "$state_bundle"
  redelete_dir "$state_legacy"
else
  note "   结果: dry-run，未等待，未删除"
fi

note "8. 检查残留"
check_path() {
  local path="$1"
  if [[ -e "$path" || -L "$path" ]]; then
    note "   仍存在 ${path}"
    status=1
  else
    note "   不存在 ${path}"
  fi
}
check_path "$app_path"
check_path "$prefs_bundle"
check_path "$prefs_legacy"
check_path "$state_bundle"
check_path "$state_legacy"
check_path "$cache_path"
check_path "$http_path"
check_path "$support_path"

note "9. 通知设置残留（只报告，不删除）"
note "   macOS 会在『系统设置 → 通知』中保留 MinaMouse 的记录，卸载脚本无法删除；这条记录不含应用数据。"

exit "$status"
