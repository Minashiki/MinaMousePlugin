# MinaMouse

一个轻量的原生 macOS 鼠标工具，用来替代厂商驱动：在菜单栏查看电量，调整 DPI。

- 原生 Swift + SwiftUI，基于 IOKit HID，不装内核扩展或驱动
- 支持罗技（HID++ 2.0）和雷蛇鼠标

## 安装与卸载

安装：在项目目录运行 `scripts/build_app.sh --install`。脚本会以 release 配置编译，生成图标，组装 `dist/MinaMouse.app`，做 ad-hoc 签名，再用 `ditto` 复制到 `/Applications/MinaMouse.app`。

卸载：运行 `scripts/uninstall.sh`。它会退出 app、注销开机启动和 Launch Services、删除 `/Applications/MinaMouse.app`，并清掉偏好设置和窗口状态。加 `--dry-run` 只打印步骤，不做改动。「系统设置 → 通知」里的 MinaMouse 记录由 macOS 保留，卸载脚本删不掉。

数据：app 只把数据存在 UserDefaults，也就是 `~/Library/Preferences/local.minamouse.MinaMouse.plist`。不往 Application Support、Caches 或其他位置写文件。第一次电量低到需要提醒时，系统才会询问通知权限。
