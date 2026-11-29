# M1 交付 r1

## 改动文件清单

- `Package.swift`：定义 `swift-tools-version: 6.0`、macOS 14+ 平台及 `MinaMouseCore`、`minamouse-cli`、`MinaMouseCoreTests` 三个 target（全部使用 Swift 6 语言模式；测试 target 添加 CLT `TestingMacros` 插件路径）。
- `Sources/MinaMouseCore/Model/HIDInterfaceInfo.swift`：定义 `HIDInterfaceInfo`、`HIDUsagePair`、`HIDPhysicalDeviceGroup`、`HIDDescriptorDump` 数据模型及十六进制/文件名格式化工具 `HexFormat`、`DescriptorFormatting`。
- `Sources/MinaMouseCore/Model/ProbeModels.swift`：定义 `HIDAccessInfo`、`HIDPPFeatureEntry`、`HIDPPDeviceSummary`、`HIDPPDeviceProbeResult`、`LogitechProbeReport` 结构化探测输出模型。
- `Sources/MinaMouseCore/HID/HIDDeviceEnumerator.swift`：基于 `IOHIDManager` 的只读设备枚举、默认过滤规则（过滤 VID `0x05AC` 和 `0`）、物理设备分组、ReportDescriptor 读取及 `IOHIDCheckAccess` 查询（全程不调用 `IOHIDDeviceOpen`）。
- `Sources/MinaMouseCore/HID/HIDReportTransport.swift`：封装单接口 `IOHIDDeviceOpen(kIOHIDOptionsTypeNone)`、`IOHIDDeviceSetReport(kIOHIDReportTypeOutput, ...)` 与 `IOHIDDeviceRegisterInputReportCallback` + `CFRunLoopRunInMode` 超时收发实现及 `IOReturn` 名称映射。
- `Sources/MinaMouseCore/Logitech/HIDPPFeatureTable.swift`：HID++ 2.0 功能 ID 名称表、类型标志位解析、HID++ 1.0/2.0 错误码映射与设备类型名称表。
- `Sources/MinaMouseCore/Logitech/HIDPPCodec.swift`：纯函数 HID++ 报文编解码、`HIDPPWhitelist` 只读白名单校验、短/长报文响应匹配、`0x8F`/`0xFF` 错误解析、协议版本/功能表/设备名分段拼接解码。
- `Sources/MinaMouseCore/Logitech/LogitechProber.swift`：提供强制白名单检查的单一发送入口 `HIDPPClient.sendRequest` 及 `LogitechProber` 全流程只读探测逻辑。
- `Sources/minamouse-cli/CLIParser.swift`：手写命令行参数解析器，支持 `list`、`dump-descriptors`、`probe-logitech` 及 `--help`/`--verbose` 与退出码 64 错误处理。
- `Sources/minamouse-cli/main.swift`：实现 `minamouse-cli` 三个子命令的文本/JSON 输出与退出码控制（`0`/`1`/`2`/`3`/`64`）。
- `Tests/MinaMouseCoreTests/MinaMouseCoreTests.swift`：11 个基于 Swift Testing 的单元测试，覆盖短报文编码、短/长报文响应匹配与通知/DJ 过滤、HID++ 1.0/2.0 错误码、协议版本、功能 ID 与类型标志位、非 16 倍数及 `0x00` 填充设备名拼接、白名单校验、描述符文件名/十六进制格式化、设备过滤分组及 Mock 端到端探测。
- `outputs/M1/*`：实机运行命令输出日志与描述符 JSON 文件（已被 `.gitignore` 忽略，不入 git）。

## 运行过的命令

> 所有命令均为环境：CLT Swift 6.4.2（`Apple Swift version 6.4.2`，`arm64-apple-macosx27.2.0`）。

| 命令 | 环境 | 退出码 | 输出摘要 | 完整输出路径 |
|---|---|---|---|---|
| `swift build` | CLT Swift 6.4.2 | 0 | 构建成功（1.07s），无 error；链接阶段有 CLT 固有搜索路径 warning（见下文） | `outputs/M1/build.txt` |
| `swift test` | CLT Swift 6.4.2 | 0 | 1 个 Suite 共 11 个测试全部通过（0.001s），无 error；链接阶段同上 warning | `outputs/M1/test.txt` |
| `swift run minamouse-cli --help` | CLT Swift 6.4.2 | 0 | 打印所有子命令与全局选项帮助信息 | `outputs/M1/help.txt` |
| `swift run minamouse-cli list` | CLT Swift 6.4.2 | 0 | 过滤 Apple 内建设备后列出 1 台物理设备 `Logitech - USB Receiver`（`0x046D:0xC54D`，`LocationID 0x00130000`），含 3 个接口（含 `0xFF00:0x0001`） | `outputs/M1/list.txt` |
| `swift run minamouse-cli list --json` | CLT Swift 6.4.2 | 0 | 输出分组后的结构化 JSON，包含全部要求字段 | `outputs/M1/list-json.txt` |
| `swift run minamouse-cli list --all` | CLT Swift 6.4.2 | 0 | 列出全部 12 组物理设备（含 Apple 内建键盘/触控板/传感器/音频 HID） | `outputs/M1/list-all.txt` |
| `swift run minamouse-cli dump-descriptors --out outputs/M1/descriptors` | CLT Swift 6.4.2 | 0 | 写出 3 个 JSON 文件（83B / 123B / 54B 非空 `reportDescriptorHex`），文件名如 `046d_c54d_00130000_ff00_0001.json` | `outputs/M1/dump-descriptors.txt`、`outputs/M1/descriptors/*.json` |
| `swift run minamouse-cli dump-descriptors` | CLT Swift 6.4.2 | 64 | 缺少必需参数 `--out <dir>` 时报错并退出 | `outputs/M1/dump-missing-out.txt` |
| `swift run minamouse-cli list --bogus` | CLT Swift 6.4.2 | 64 | 遇到未知参数 `--bogus` 时报错并退出 | `outputs/M1/unknown-flag.txt` |
| `swift run minamouse-cli probe-logitech` | CLT Swift 6.4.2 | 0 | 鼠标唤醒状态实测成功，读出 `PRO X 2` 完整 32 项功能表与汇总 | `outputs/M1/probe-logitech.txt` |
| `swift run minamouse-cli probe-logitech --json` | CLT Swift 6.4.2 | 3 | 执行该次时鼠标刚好进入休眠，`devIdx 0x01` 超时无响应，验证了退出码 `3` 与 JSON 结构 | `outputs/M1/probe-logitech-json.txt` |
| `swift run minamouse-cli probe-logitech --verbose` | CLT Swift 6.4.2 | 0 | 鼠标唤醒状态实测成功，stderr 完整记录每条 `TX:`/`RX (matched):` 原始十六进制报文 | `outputs/M1/probe-logitech-verbose.txt` |

### 编译链接 Warning 列表

在 `swift build` / `swift test` / `swift run` 链接阶段出现以下 CLT 环境固有搜索路径警告（非代码问题，无 Swift 编译警告）：
- `ld: warning: search path '/Library/Developer/CommandLineTools/Developer/Library/Frameworks' not found`
- `ld: warning: search path '/Library/Developer/CommandLineTools/Developer/usr/lib' not found`

### 代码合规检查

- 全库搜索 `kIOHIDReportTypeFeature`、`IOHIDRequestAccess`、`kIOHIDOptionsTypeSeizeDevice`：0 匹配（无任何调用）。
- `IOHIDDeviceSetReport` 仅存在于 `IOKitHIDReportTransport.sendAndReceive` 中，且唯一业务入口为 `HIDPPClient.sendRequest`（先调用 `HIDPPWhitelist.validate`，后由 `HIDPPCodec.encodeShortRequest` 再次校验）。
- `IOHIDDeviceOpen` 仅使用 `kIOHIDOptionsTypeNone`，且仅对 `VID == 0x046D` 且 `DeviceUsagePairs` 含 `0xFF00` 的接口调用；`list` 与 `dump-descriptors` 全程不打开任何设备。

## 真机探测结果摘要

- **接口与权限状态**：
  - 接口：`Logitech USB Receiver`，`VID=0x046D`，`PID=0xC54D`，`LocationID=0x00130000`，`PrimaryUsagePage=0xFF00`，`PrimaryUsage=0x0001`，`DeviceUsagePairs=[0xFF00:0x0001, 0xFF00:0x0002]`，Report Size（In/Out/Feature）=`20 / 20 / 1`。
  - `IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)`：`unknown (kIOHIDAccessTypeUnknown)`（`raw=2`，未授权输入监控）。
  - `IOHIDDeviceOpen(kIOHIDOptionsTypeNone)`：`0x00000000 (kIOReturnSuccess)`——**打开罗技 `0xFF00` 接口并收发 HID++ 报文不需要「输入监控」权限**。
- **各 `devIdx` 探测结果**：
  - `0xFF`（接收器自身）：返回 HID++ 1.0 错误 `0x01 ERR_INVALID_SUBID`（报文 `10 FF 8F 00 1A 01 00`），说明 Lightspeed 接收器自身为 HID++ 1.0 协议。
  - `0x01`（已配对鼠标）：
    - 协议版本：**HID++ 4.2**（ping byte `0xAA` 原样回显，`RX: 11 01 00 1A 04 02 AA ...`）。
    - 设备名与类型：**`PRO X 2`**（长度 7 字节，类型 `0x03 Mouse`）。
    - 注意：鼠标进入无线休眠时对 `0x01` ping 超时无响应（退出码 `3`），轻动鼠标唤醒后即可完整响应；所有 HID++ 2.0 响应均以 **20 字节长报文（`0x11`）** 返回。
  - `0x02` ~ `0x06`（未配对槽位）：立即返回 HID++ 1.0 错误 `0x08 ERR_UNKNOWN_DEVICE`（报文 `10 02..06 8F 00 1A 08 00`）。
- **功能表要点（共 32 项，仅列关键项）**：
  - `[0x01] 0x0001 FEATURE_SET v2`
  - `[0x02] 0x0003 DEVICE_FW_VERSION v7`
  - `[0x03] 0x0005 DEVICE_NAME v5`
  - `[0x04] 0x1D4B WIRELESS_DEVICE_STATUS v0`
  - `[0x06] 0x1004 UNIFIED_BATTERY v5`
  - `[0x09] 0x2202 EXTENDED_ADJUSTABLE_DPI v0`
  - `[0x0C] 0x8061 EXTENDED_ADJUSTABLE_REPORT_RATE v0`
  - `[0x0D] 0x8100 ONBOARD_PROFILES v0`
  - `[0x10]..[0x20]` 中包含部分 `0x60`/`0x70` 隐藏工程功能（如 `0x1802 DEVICE_RESET`、`0x1830 POWER_MODES`、`0x1861 BATTERY_LEVELS_CALIBRATION` 等）。
- **汇总**：
  - 电量功能：`0x1004 (UNIFIED_BATTERY)`（v5）
  - DPI 功能：`0x2202 (EXTENDED_ADJUSTABLE_DPI)`（v0）
  - 板载配置：支持 `0x8100 (ONBOARD_PROFILES)`（v0）

## 偏离 spec 的地方及原因

1. **`Package.swift` 中 `MinaMouseCoreTests` 添加了 `.unsafeFlags(["-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"])`**：
   - 原因：本机仅装有 CLT（Swift 6.4.2），`libTestingMacros.dylib` 位于 `/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing/` 子目录。默认 `swift test`（SwiftPM 6.4 默认构建系统）不会自动加载该子目录的宏插件，会报 `plugin for module 'TestingMacros' not found`；而在 `MinaMouseCoreTests` target 添加该 `-plugin-path` 后，直接执行 `swift test`（不带额外参数）即可正常编译运行。
2. **版本字段获取方式**：
   - 原因：`IFeatureSet`（`0x0001`）在早期 HID++ 2.0 版本中 `getFeatureID` 只保证前 3 字节（featureID + typeFlags），而白名单内的 `IRoot.getFeature`（`0x0000` fn0）可直接返回 `(index, typeFlags, version)`。探测流程在 `IFeatureSet.getFeatureID(i)` 之后对每个功能补充调用了一次白名单内的 `IRoot.getFeature(featureID)` 来读取准确版本号（实测 `PRO X 2` 的 `IFeatureSet` 为 v2，两者返回一致）。

## 未完成或存疑的点

1. **兰族 Maya X 与雷蛇鼠标实机验证**：本次验收环境仅接入了罗技 Lightspeed 接收器与 GPW3（`PRO X 2`），未接入兰族 Maya X 或雷蛇鼠标，待用户后续接入时直接用 `minamouse-cli list` 和 `dump-descriptors` 抓取原始接口与描述符。
2. **SwiftPM `MinaMouseCoreTests` 在完整 Xcode 环境下的兼容性**：`Package.swift` 中的 `-plugin-path` 指向 CLT 路径；若未来在安装了 Xcode 且未装 CLT 的机器上构建，可能需视环境调整或移除该 flag。

## 建议写入 PLAN 的内容

- **[实测] 权限结论**：macOS 27.2.1 下，`IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)` 返回 `unknown (raw=2)` 时，`IOHIDDeviceOpen(kIOHIDOptionsTypeNone)` 仍可成功打开罗技 Lightspeed 接收器 `0xFF00` 接口并正常收发 HID++ 报文，**无需「输入监控」权限**。
- **[实测] GPW3（G Pro X Superlight 2）硬件与协议确认**：
  - 接收器 `0x046D:0xC54D` 的 `devIdx 0xFF` 为 HID++ 1.0；鼠标配对在 `devIdx 0x01`，设备名为 `PRO X 2`，协议版本 **HID++ 4.2**；所有响应均以 20 字节长报文（Report ID `0x11`）返回。
  - 电量协议确认使用 **`0x1004` (`UNIFIED_BATTERY` v5)**（非 `0x1000`/`0x1001`）。
  - DPI 协议确认使用 **`0x2202` (`EXTENDED_ADJUSTABLE_DPI` v0)**（非 `0x2201`）。
  - 支持 **`0x8100` (`ONBOARD_PROFILES` v0)**，M2 实现 DPI 设置时需注意板载配置模式的影响。
  - 无线休眠时 `devIdx 0x01` 会对 ping 超时，未配对槽位 `0x02..0x06` 立即返回 `0x8F` `0x08 (ERR_UNKNOWN_DEVICE)`。
- **[实测] CLT Swift 6.4.2 Swift Testing 插件路径**：CLT 6.4.2 中 `libTestingMacros.dylib` 位于 `/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing`，需要在测试 target 配置 `-plugin-path` 才能使裸 `swift test` 正常展开 `@Suite`/`@Test` 宏。
