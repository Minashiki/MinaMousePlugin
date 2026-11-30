<p align="center">
  <img src="assets/readme/icon.png" width="128" height="128" alt="MinaMouse 图标">
</p>

<h1 align="center">MinaMouse</h1>

<p align="center">一个轻量的原生 macOS 鼠标工具，用来替代厂商驱动：在菜单栏查看电量，调整 DPI。</p>

<p align="center">
  <img src="assets/readme/panel-light.png" width="360" alt="菜单栏面板（浅色）">
  &nbsp;
  <img src="assets/readme/panel-dark.png" width="360" alt="菜单栏面板（深色）">
</p>

## 功能

- **菜单栏常驻**：图标旁显示电量百分比，充电时带闪电，电量低时带感叹号。点开是一块 Liquid Glass 面板：电量圆环、当前 DPI，以及板载的 5 个 DPI 档位。
- **主窗口**：设备列表、电量与更新时间、DPI 档位切换、连接方式和协议等设备信息。
- **热插拔**：插拔接收器、鼠标开关机或休眠，界面都会自动更新。
- **低电量通知**：电量降到 15% 和 5% 时各提醒一次，充电后重置。
- **开机时启动**：在主窗口侧栏底部打开，启动后只在菜单栏，不占 Dock。
- **原生且克制**：Swift + SwiftUI，基于 IOKit HID，不装内核扩展或驱动；平时只读，只有你点档位时才会向鼠标发一条切档命令。

<p align="center">
  <img src="assets/readme/main-window.png" width="720" alt="主窗口">
</p>

## 支持的设备

- 罗技 HID++ 2.0 无线鼠标（Lightspeed 接收器）。已在 PRO X Superlight 2 上实测。
- 雷蛇等其他品牌：计划中，尚未支持。

需要 macOS 26 或更新版本（界面使用 Liquid Glass）。

## 工作原理

<p align="center">
  <img src="assets/readme/how-it-works.svg" width="860" alt="工作原理：界面 ↔ MouseStore ↔ 设备会话 ↔ HID++ 2.0 ↔ 罗技鼠标">
</p>

## 安装与卸载

安装：在项目目录运行 `scripts/build_app.sh --install`。脚本会以 release 配置编译，生成图标，组装 `dist/MinaMouse.app`，做 ad-hoc 签名，再用 `ditto` 复制到 `/Applications/MinaMouse.app`。

卸载：运行 `scripts/uninstall.sh`。它会退出 app、注销开机启动和 Launch Services、删除 `/Applications/MinaMouse.app`，并清掉偏好设置和窗口状态。加 `--dry-run` 只打印步骤，不做改动。「系统设置 → 通知」里的 MinaMouse 记录由 macOS 保留，卸载脚本删不掉。

数据：app 只把数据存在 UserDefaults，也就是 `~/Library/Preferences/local.minamouse.MinaMouse.plist`。不往 Application Support、Caches 或其他位置写文件。第一次电量低到需要提醒时，系统才会询问通知权限。
