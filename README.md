<p align="center">
  <img src="assets/readme/icon.png" width="128" height="128" alt="MinaMouse 图标">
</p>

<h1 align="center">MinaMouse</h1>

<p align="center">一个轻量的原生 macOS 鼠标工具，用来替代罗技、雷蛇的厂商驱动：在菜单栏查看电量，调整 DPI。</p>

<p align="center">
  <img src="assets/readme/panel-light.png" width="360" alt="菜单栏面板（浅色）">
  &nbsp;
  <img src="assets/readme/panel-dark.png" width="360" alt="菜单栏面板（深色）">
</p>

## 功能

- **菜单栏常驻**：图标旁显示电量百分比，充电时带闪电，电量低时带感叹号。点开是一块 Liquid Glass 面板：电量圆环、当前 DPI，以及罗技板载的 5 个 DPI 档位。
- **主窗口**：设备列表、电量与更新时间、DPI 调整、连接方式和协议等设备信息。罗技和雷蛇可以同时连接，显示在同一个列表里。
- **DPI 调整**：罗技在板载的 5 个档位之间切换，选中的档位保存在鼠标上。雷蛇用滑块（100–6400）或输入框（100–50000）设置，这是**临时设置**：鼠标休眠、拔插接收器之后仍然有效，鼠标关机后恢复为鼠标里保存的值。
- **热插拔**：插拔接收器、鼠标开关机或休眠，界面都会自动更新。
- **低电量通知**：电量降到 15% 和 5% 时各提醒一次，充电后重置。
- **开机时启动**：在主窗口侧栏底部打开，启动后只在菜单栏，不占 Dock。
- **原生且克制**：Swift + SwiftUI，基于 IOKit HID，不装内核扩展或驱动；平时只读，只有你切换档位或调整 DPI 时才会向鼠标发命令，不会改动鼠标里保存的各档 DPI 数值。

<p align="center">
  <img src="assets/readme/main-window.png" width="720" alt="主窗口">
</p>

## 支持的设备

- 罗技 HID++ 2.0 无线鼠标（Lightspeed 接收器）。已在 PRO X Superlight 2 上实测。
- 雷蛇 Viper V4 Pro（无线接收器）。已实测电量、充电状态和 DPI。其他雷蛇型号暂不支持。
- 其他品牌：计划中，尚未支持。

需要 macOS 26 或更新版本（界面使用 Liquid Glass）。

## 工作原理

<p align="center">
  <img src="assets/readme/how-it-works.svg" width="860" alt="工作原理：界面 ↔ MouseStore ↔ 设备会话 ↔ 罗技鼠标（HID++ 2.0）和雷蛇鼠标（雷蛇报文）">
</p>

## 安装

1. 从 [Releases](https://github.com/Minashiki/MinaMousePlugin/releases) 下载最新的 `MinaMouse-<版本>.dmg` 并打开，把 MinaMouse 拖进「应用程序」。
2. 第一次打开时，macOS 会提示无法验证开发者。原因是 MinaMouse 只做了 ad-hoc 签名，没有经过 Apple 公证。处理方法：
   - 打开「系统设置 → 隐私与安全性」，在页面下方找到 MinaMouse，点「仍要打开」；
   - 或者在终端运行：`xattr -dr com.apple.quarantine /Applications/MinaMouse.app`
3. 打开后，MinaMouse 出现在菜单栏，没有 Dock 图标。

## 卸载

1. 如果打开过「开机时启动」，先在主窗口侧栏把它关掉。
2. 退出 MinaMouse，把它从「应用程序」移到废纸篓。
3. 删除偏好设置：`defaults delete local.minamouse.MinaMouse`

「系统设置 → 通知」里的 MinaMouse 记录由 macOS 保留，无法删除；这条记录不含应用数据。

## 数据

app 只把数据存在 UserDefaults，也就是 `~/Library/Preferences/local.minamouse.MinaMouse.plist`。不往 Application Support、Caches 或其他位置写文件。第一次电量低到需要提醒时，系统才会询问通知权限。
