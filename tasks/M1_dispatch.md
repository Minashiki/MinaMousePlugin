# M1 派发：设备探测（只读）

> 实现者：Cursor。协调者：Claude。本 spec 自包含，开工前请完整读一遍。
>
> **流程例外（用户批准，2026-11-29）**：WORKFLOW 指定的 Cursor 模型 Grok 4.7 High 报 High Load，无法响应。本里程碑的 Cursor 改用 `gemini-4-hydrogen-high`（Gemini 4 Hydrogen High，没有 Fast 版本）。
> - 第一次派发 `ctx_1a1fc0d7bd3f`（Grok 4.7 High）：报 High Load，没有改动任何文件，已停止。
> - 第二次派发 `ctx_4be52d99a42d`（Gemini 4 Neon High）：用户因额度消耗太快叫停，没有改动任何文件，已停止。

## 1. 背景

MinaMouse 是一个原生 macOS 鼠标工具（Swift + SwiftUI + IOKit HID），用来替代罗技和雷蛇的厂商驱动，主要功能是查看电量和调整 DPI。仓库目前只有 `.gitignore` 和 `README.md`（基线提交 `451862a`）。

M1 要做三件事：搭好 Swift Package 骨架；做一个命令行工具，把本机的 HID 鼠标设备列清楚；对罗技设备做只读的 HID++ 探测，摸清它支持哪些功能。M1 **不做**电量读取、DPI 读写和 UI，**也不做**雷蛇、兰族的协议，这些都在后面的里程碑。

本机已知情况（Claude 实测）：

- macOS 27.2.1，arm64，Swift 6.4.2（只有 Command Line Tools，**没有 Xcode**）。
- 罗技 Lightspeed 接收器 VID `0x046D`、PID `0xC54D`，通过扩展坞的 USB Hub（VIA Labs `0x2109:0x2817`）连接。它有一个 PrimaryUsagePage `0xFF00` 的厂商接口，HID++ 就走这个接口。配对的鼠标应该是 G Pro X Superlight 2，这一点还是推测，需要 M1 确认。
- 用户可能会在验收时接上兰族 Maya X（协议未知）。雷蛇鼠标这次不在。
- 已验证：Command Line Tools 能编译 SwiftUI、链接 IOKit、运行 Swift Testing（`import Testing`）。XCTest 未验证，**不要用**。

## 2. 运行环境（硬性要求）

- 只用系统 Command Line Tools 自带的工具链：`swift build`、`swift test`、`swift run`。
- **不引入任何第三方依赖**（包括 swift-argument-parser），不用 brew、pip、conda，不装任何东西，不联网下载依赖。
- 不装 Xcode，也不调用 `xcodebuild`。
- 交付记录里列出的每条命令都写明「环境：CLT Swift 6.4.2」。

## 3. 范围与文件权限

**可以新建或修改的文件：**

- `Package.swift`
- `Sources/MinaMouseCore/**`
- `Sources/minamouse-cli/**`
- `Tests/MinaMouseCoreTests/**`
- `outputs/M1/**`（运行日志，不入 git）
- `tasks/M1_delivery_r1.md`（交付记录）

**受保护的文件（不得修改、删除或改名）：**

`Docs/**`（包括 `Docs/PLAN.md`、`Docs/WORKFLOW.md`）、`.gitignore`、`README.md`、`tasks/M1_dispatch.md`。

**禁止的操作：** `git commit`、`git add`、`git push`，以及任何修改 git 配置（包括作者信息）的操作。git 提交由 Claude 统一做。

## 4. 包结构

- `swift-tools-version: 6.0`，`platforms: [.macOS(.v14)]`。
- 三个 target：
  - `MinaMouseCore`：library，只依赖 Foundation 和 IOKit；
  - `minamouse-cli`：executable，依赖 Core；
  - `MinaMouseCoreTests`：Swift Testing。
- 本次**不建** App target（留给 M3）。
- 优先用 Swift 6 语言模式。如果 IOKit 的 C 回调和严格并发检查实在冲突，可以只对需要的 target 用 `.v5`，在交付记录里说明原因。

建议的目录（可以微调，调整了要在交付记录里说明）：

```
Sources/MinaMouseCore/HID/        # IOHIDManager 枚举、属性读取、打开设备、收发报文
Sources/MinaMouseCore/Logitech/   # HID++ 报文编解码、功能名表、探测流程
Sources/MinaMouseCore/Model/      # HIDInterfaceInfo 等数据结构（Codable，用于 JSON 输出）
Sources/minamouse-cli/            # 手写参数解析和子命令
```

原则：协议的编解码写成纯函数（输入字节，输出结构体或错误），和 IOKit 完全分开，这样可以写单元测试。

## 5. 功能要求

### 5.1 `minamouse-cli list [--all] [--json]`

- 用 IOHIDManager 枚举 HID 接口，**只读属性，不调用 `IOHIDDeviceOpen`**。
- 默认过滤掉 VendorID 为 `0x05AC` 和 `0` 的设备（Apple 内建设备）。加 `--all` 时全部显示。
- 每个接口输出这些字段：VendorID、ProductID（十六进制）、Manufacturer、Product、Transport、LocationID（十六进制）、PrimaryUsagePage/PrimaryUsage（十六进制）、DeviceUsagePairs、MaxInput/Output/FeatureReportSize、SerialNumber（有就输出）。
- 按物理设备分组：同一个 VID、PID、LocationID 的接口归为一组。
- 文本输出要人眼能看懂；`--json` 输出结构化 JSON。
- 没有设备时，打印提示并以退出码 0 结束。

### 5.2 `minamouse-cli dump-descriptors --out <dir> [--all]`

- 过滤规则和 `list` 一样，同样**不打开设备**。
- 每个接口写一个 JSON 文件，包含 5.1 里的全部属性，再加上 `ReportDescriptor` 属性的原始字节（十六进制字符串）。
- 文件名格式：`<vid>_<pid>_<locationid>_<usagepage>_<usage>.json`。
- `--out` 目录不存在就自动创建。不传 `--out` 就报错退出，**没有默认路径**。
- 用途：以后分析兰族 Maya X 等未知协议时作为原始资料。

### 5.3 `minamouse-cli probe-logitech [--json] [--timeout-ms N]`

只读探测罗技 HID++ 设备。

**1. 找接口**

找 VendorID 为 `0x046D`、并且 DeviceUsagePairs 里有 UsagePage `0xFF00` 的接口，用 `kIOHIDOptionsTypeNone` 打开（**不能 seize**）。

- 打开失败时，输出 IOReturn 的十六进制码，比如 `0xE00002E2` 是 `kIOReturnNotPermitted`。
- 同时输出 `IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)` 的结果。**只查询，不调用 `IOHIDRequestAccess`**，不要触发系统的授权弹窗。
- 打开成功也要输出这两项，因为「需不需要输入监控权限」是这次要确认的事实之一。

**2. 收发报文**

- 用 `IOHIDDeviceSetReport(kIOHIDReportTypeOutput, …)` 发送。
- 用 `IOHIDDeviceRegisterInputReportCallback` 加 `CFRunLoopRunInMode` 接收，每次请求都要有超时，默认 1000ms，可以用参数调整。
- 两种报文格式：
  - 短报文：`[0x10, devIdx, featIdx, (fn<<4)|swid, p0, p1, p2]`，共 7 字节；
  - 长报文：`[0x11, devIdx, featIdx, (fn<<4)|swid, p0…p15]`，共 20 字节。
- 发出去的请求一律用短报文；接收时短报文、长报文都要能解析，响应可能以长报文的形式回来。
- `swid` 用非 0 值（比如 `0x0A`），这样能和设备主动发的通知区分开。
- 按 devIdx、featIdx 和 `fn|swid` 字节匹配响应。不匹配的报文（比如 `0x20` 开头的 DJ 报文、通知）忽略掉。在 `--verbose` 模式下可以把它们打印出来。
- 两种错误响应都要识别：
  - HID++ 1.0 错误：`[0x10, devIdx, 0x8F, 原featIdx, 原fn|swid, errCode, 0]`；
  - HID++ 2.0 错误：`[0x11, devIdx, 0xFF, 原featIdx, 原fn|swid, errCode, …]`。
  - 错误码要转成名字输出，名字可以参考 Solaar 的 `hidpp10_constants` 和 `hidpp20_constants`。查不到的输出十六进制。

**3. 探测流程（每个 devIdx 依次执行）**

- 依次探测 devIdx `0xFF`（接收器本身）和 `0x01` 到 `0x06`。
- **Ping**：IRoot（featIdx `0x00`）function 1 getProtocolVersion，参数 `[0, 0, pingByte]`。
  - 回复正常：从响应里读出协议版本号 major.minor，并检查 pingByte 是否原样回来；
  - 回复 `0x8F` 错误：标记为 HID++ 1.0 设备或设备不在线，并输出错误码；
  - 超时：标记为「无响应」，可能是设备休眠，需要动一下鼠标。
- 对协议版本 2.0 及以上的 devIdx，继续查这些信息：
  - **功能表**：先调 IRoot fn0 getFeature(`0x0001`)，得到 IFeatureSet 的 index。再调 IFeatureSet fn0 getCount，然后对 i = 1…count 调 fn1 getFeatureID(i)。每一项输出 index、功能 ID（十六进制）、类型标志位、版本号和已知名字。
  - **设备名**：先调 IRoot getFeature(`0x0005`)。如果设备支持，就调 fn0 getCount 得到名字长度，然后按 charIndex 循环调 fn1 getDeviceName 拼出完整名字，再调 fn2 getDeviceType 得到设备类型。
- 功能名表**至少**要包含这些：
  - `0x0000` ROOT、`0x0001` FEATURE_SET、`0x0002` FEATURE_INFO、`0x0003` DEVICE_FW_VERSION、`0x0005` DEVICE_NAME、`0x0007` DEVICE_FRIENDLY_NAME、`0x0020` CONFIG_CHANGE；
  - `0x1000` BATTERY_STATUS、`0x1001` BATTERY_VOLTAGE、`0x1004` UNIFIED_BATTERY、`0x1D4B` WIRELESS_DEVICE_STATUS；
  - `0x2201` ADJUSTABLE_DPI、`0x2202` EXTENDED_ADJUSTABLE_DPI；
  - `0x8060` REPORT_RATE、`0x8061` EXTENDED_ADJUSTABLE_REPORT_RATE、`0x8100` ONBOARD_PROFILES。

  其余可以按 Solaar 的 `hidpp20_constants.FEATURE` 补充，不认识的就输出 `UNKNOWN`。
- 最后输出一段汇总：每个在线的设备支持哪个电量功能（`0x1000`、`0x1001` 或 `0x1004`）、哪个 DPI 功能（`0x2201` 或 `0x2202`），以及有没有板载配置功能（`0x8100`）。

**4. 安全白名单（硬性要求）**

- 发送 HID++ 请求的唯一入口，必须在代码里检查 (功能 ID, function) 是否在下面的白名单里，不在就抛错，不发送：
  - `0x0000` 的 fn0、fn1；
  - `0x0001` 的 fn0、fn1；
  - `0x0005` 的 fn0、fn1、fn2。
- 白名单检查要写单元测试。
- M1 **禁止**这些操作：
  - 发送 feature report（`kIOHIDReportTypeFeature`）；
  - 读写 HID++ 1.0 寄存器（subId `0x80` 到 `0x83`）；
  - 调用任何 setter，或者白名单以外的任何 function。
- 不能打开罗技 `0xFF00` 接口以外的任何接口。

**5. 退出码**

| 退出码 | 含义 |
|---|---|
| 0 | 至少有一个 devIdx 返回了 HID++ 2.0 功能表 |
| 2 | 没找到罗技 `0xFF00` 接口 |
| 3 | 找到了接口，但没有任何 HID++ 2.0 设备响应（比如鼠标休眠了） |
| 1 | 其他错误，比如打开接口失败 |

退出码 2 和 3 是**正常的探测结果，不算实现失败**。

### 5.4 通用要求

- 参数解析手写；`--help` 要列出所有子命令和参数；不认识的参数要报错，退出码 64。
- 加 `--verbose` 时，每次收发都打印原始字节的十六进制。

## 6. 单元测试（`swift test`，不依赖硬件）

至少覆盖以下内容：

1. 短报文请求的编码（devIdx、featIdx、fn、swid、参数位置都要对）；
2. 短报文、长报文响应的解码，以及按 swid、fn 匹配的逻辑；
3. 识别 HID++ 1.0（`0x8F`）和 2.0（`0xFF`）错误，并转成错误码的名字；
4. 解析 getProtocolVersion 的响应；
5. 解析 getFeatureID 的响应，包括类型标志位；
6. 设备名分段拼接：名字长度不是 16 的整数倍，以及末尾有 `0x00` 填充的情况；
7. 白名单：允许的请求放行，不允许的（比如 `0x2201` fn2）抛错；
8. `dump-descriptors` 的文件名生成规则和十六进制格式化。

测试用的字节样例按协议格式手工构造，在测试代码的注释里写明是「构造样例」。如果拿到了真机的抓包数据，可以额外加，注明「真机样例」。

## 7. 验收标准

Claude 会在审查时复跑以下检查：

1. `swift build` 和 `swift test` 都通过，退出码 0，没有 error。warning 要在交付记录里列出来。
2. `swift run minamouse-cli list` 在本机能列出罗技接收器（`046D:C54D`），并显示出它的 `0xFF00` 接口。
3. `swift run minamouse-cli dump-descriptors --out outputs/M1/descriptors` 为罗技接收器的每个接口生成 JSON，里面有非空的 ReportDescriptor。
4. `swift run minamouse-cli probe-logitech` 的输出能看清楚：接收器那个 devIdx 的结果、哪个 devIdx 是鼠标、鼠标的名称、完整功能表、电量/DPI/板载配置汇总、打开接口的结果和输入监控权限状态。
   - 如果 Cursor 运行时鼠标在休眠（退出码 3），把输出原样记录下来，并在交付记录里写「需要用户动一下鼠标后复跑」，由用户来验证。
5. 代码检查：搜索 `kIOHIDReportTypeFeature`、`IOHIDRequestAccess`、`kIOHIDOptionsTypeSeizeDevice`，不能有任何调用。白名单是发送请求的唯一入口。
6. 受保护文件的 sha256 没有变化。`git status` 里的改动没有超出第 3 节允许的范围。

## 8. 交付记录 `tasks/M1_delivery_r1.md` 的格式

```
# M1 交付 r1
## 改动文件清单          （路径 + 一句话说明）
## 运行过的命令          （每条命令：环境、退出码、输出摘要；完整输出放在 outputs/M1/*.txt 并给出路径）
## 真机探测结果摘要      （devIdx、协议版本、设备名、功能表要点、权限状态）
## 偏离 spec 的地方及原因
## 未完成或存疑的点
## 建议写入 PLAN 的内容  （例如实测得到的事实，由 Claude 决定是否写入）
```

完整输出用 `swift run minamouse-cli <cmd> 2>&1 | tee outputs/M1/<cmd>.txt` 保存。

## 9. 耗时估计

首次构建实测约 20 秒（在 scratchpad 的最小包上）。所有命令都应该在几秒内跑完，没有长任务。
