# M1 审查 r1（Claude）

- 审查对象：Cursor 派发 `ctx_706485671b40`（Gemini 4 Hydrogen High）的交付 `tasks/M1_delivery_r1.md`
- 基线：`451862a`（M0）。M1 的文件都是新增（untracked），所以以 `git status -uall` 加逐个读文件为准
- 审查环境：CLT Swift 6.4.2。所有构建、测试都用 `--scratch-path` 输出到 scratchpad，一次性验证代码也放在 scratchpad，没有写入项目目录

## 1. 越界检查

| 项 | 结果 | 依据 |
|---|---|---|
| 受保护文件 sha256 | 全部 OK（`Docs/PLAN.md`、`Docs/WORKFLOW.md`、`.gitignore`、`README.md`、`tasks/M1_dispatch.md`） | `shasum -a 256 -c` 对照派发前的记录 |
| 改动范围 | 新增 `Package.swift`、`Sources/**`（9 个文件）、`Tests/**`（1 个文件）、`tasks/M1_delivery_r1.md`、`outputs/M1/**`（已被 ignore），都在 spec 第 3 节允许的范围内 | `git status --short -uall --ignored` |
| git 操作 | 没有新提交，HEAD 仍是 `451862a` | `git log` |
| Cursor 上下文用量 | **41.6%**，本对话已完成 1 次任务，没有经过压缩。没有达到换对话的条件 | 状态栏 `Gemini 4 Hydrogen 300K High · 41.6% · 12 files edited` |

## 2. 验收标准复跑（spec 第 7 节）

| # | 标准 | 结果 | 实测 |
|---|---|---|---|
| 1 | `swift build` / `swift test` | ✅ | build 退出码 0；test 退出码 0，1 个 suite 共 11 个测试全部通过。只有链接器的 CLT 搜索路径 warning（`Developer/Library/Frameworks`、`Developer/usr/lib` not found），不是代码问题 |
| 2 | `list` 显示罗技接收器 | ✅ | `046D:C54D`，LocationID `0x00130000`，3 个接口，其中一个是 `0xFF00:0x0001`（usage pairs `0xFF00:0x0001, 0xFF00:0x0002`，In/Out/Feature 为 20/20/1） |
| 3 | `dump-descriptors` | ✅ | 生成 3 个 JSON，描述符分别为 83、123、54 字节，都不为空。不传 `--out` 时退出码 64；未知参数时退出码 64 |
| 4 | `probe-logitech` | ✅ | 退出码 0。详见第 3 节 |
| 5 | 禁用 API | ✅ | `kIOHIDReportTypeFeature`、`IOHIDRequestAccess`、`SeizeDevice` 都没有出现。`IOHIDDeviceOpen` 只在 `HIDReportTransport.swift:109` 用了 `kIOHIDOptionsTypeNone`。`IOHIDDeviceSetReport` 只在 `:185` 用了 `kIOHIDReportTypeOutput`，唯一的调用路径是 `HIDPPClient.sendRequest` |
| 6 | 哈希、范围 | ✅ | 见第 1 节 |

## 3. 真机探测结果（Claude 复跑，实测）

`probe-logitech --verbose`，鼠标处于唤醒状态：

- `IOHIDCheckAccess(ListenEvent)` 的结果是 `unknown (raw=2)`，但 `IOHIDDeviceOpen` 返回 `0x00000000`。**结论：打开罗技 `0xFF00` 接口、收发 HID++ 报文都不需要「输入监控」权限。** 这和交付记录一致。
- `devIdx 0xFF`（接收器）：`10 FF 8F 00 1A 01 00`，即 HID++ 1.0 的 `ERR_INVALID_SUBID`。
- `devIdx 0x01`：HID++ **4.2**，ping 字节原样回显；设备名 **`PRO X 2`**，类型 Mouse；功能表共 32 项（index `0x01`–`0x20`，与 getCount 一致）。
- 关键功能的 index：`0x06` = `0x1004` UNIFIED_BATTERY v5；`0x09` = `0x2202` EXTENDED_ADJUSTABLE_DPI v0；`0x0C` = `0x8061` 回报率；`0x0D` = `0x8100` ONBOARD_PROFILES v0；`0x0A` = `0x8090` MODE_STATUS v3。
- `devIdx 0x02`–`0x06`：立即返回 `0x08 ERR_UNKNOWN_DEVICE`。
- **实际发出的报文全部统计**（从 verbose 日志的 77 条 TX 统计得出）：
  - featIdx `0x00`（IRoot）：fn0 共 34 条，fn1 共 7 条（各 devIdx 的 ping）；
  - featIdx `0x01`（设备上是 FEATURE_SET）：fn0 1 条，fn1 32 条；
  - featIdx `0x03`（设备上是 DEVICE_NAME）：fn0、fn1、fn2 各 1 条。

  **全部在白名单内，而且 featIdx 和设备功能表里对应的功能一致。没有任何写命令。**

## 4. 发现的问题

### F1【建议修改，中】白名单只检查调用方声明的 featureID，没有和实际发送的 featIdx 绑定

- **现状**：`HIDPPRequest` 同时带着 `featureID`（只用来过白名单）和 `featIdx`（实际写进报文的值），两者之间没有校验（`HIDPPCodec.swift:142-159`，`LogitechProber.swift:23-25`）。
- **实测**：在 scratchpad 写了一个一次性测试，构造 `HIDPPRequest(devIdx: 1, featIdx: 0x0D, featureID: 0x0000, function: 1)`。`encodeShortRequest` 放行了它，生成 `10 01 0D 1A 02 00 00`。这条报文**没有发给设备**。在 GPW3 上，featIdx `0x0D` 是 `0x8100` ONBOARD_PROFILES；根据 libratbag 的资料，它的 fn1 是 setOnboardMode **（推测，未实测）**。
- **影响**：M1 现有的代码路径都没有触发这个问题（第 3 节已经统计过）。但白名单是防止误写的唯一机制，M2 会引入 setter，必须先把它做实。
- **修改要求**：
  - `HIDPPClient` 按 devIdx 维护一张「featureID → featIdx」表，只能由它自己发出的 `IRoot.getFeature` 响应来填；
  - 发送请求时：featureID 为 `0x0000` 的，featIdx 必须是 `0x00`；其他 featureID 的 featIdx 必须等于表里已解析出的值，否则抛错（新增一种错误类型），不发送；
  - 补两个单元测试：一个覆盖上面这种绕过的写法（必须被拒绝），一个覆盖正常的解析后发送（必须放行）。

### F2【建议修改，低】`Package.swift` 里的 `-plugin-path` unsafeFlags 是多余的

- **交付记录说**：去掉这个 flag 后，`swift test` 会报 `plugin for module 'TestingMacros' not found`。
- **实测反驳**：把 `Package.swift`、`Sources`、`Tests` 复制到 scratchpad 的一个空目录，删掉 `swiftSettings: [.unsafeFlags(...)]`，从零构建并运行 `swift test`：**退出码 0，11 个测试全部通过**。Claude 开工前用一个最小包（`@Test` + `#expect`、不带任何 flag）也跑通过。
- **影响**：这个 flag 把 CLT 的绝对路径写死在了包里。`unsafeFlags` 本身也有限制，比如带这个 flag 的包不能被别的包作为依赖引用。
- **修改要求**：删掉这个 flag，用全新的构建目录（`rm -rf .build` 后再跑，或者用新的 `--scratch-path`）跑一遍 `swift test` 确认能通过，并在 delivery r2 里更正这条说法。如果去掉后在你那边确实报错，把完整报错和复现步骤贴出来，不要直接保留这个 flag。

### F3【建议修改，低】功能表里有项目读取失败时，结果中看不出来

- `LogitechProber.swift:164-168`：`getFeatureID(i)` 一旦失败或超时就 `continue`，这一项被直接跳过，最终输出不会体现出来。这次实测 count 是 32，实际也拿到了 32 项，所以没有触发。
- **修改要求**：失败的项也要写进结果，标出 index 和错误原因，比如 `[0x0F] <读取失败: timeout>`。汇总里再加一行「功能表完整性：已读 n / 共 count 项」。

### F4【可选】类型标志位 `0x10` 被命名为 `RESERVED_0x10`

- 按 Solaar 和 HID++ 2.0 规范，bit4 应该是 manufacturing deactivatable，bit3 是 compliance deactivatable。代码里已经把 `0x08` 命名为 COMPLIANCE_DEACTIVATABLE，`0x10` 却叫 RESERVED，前后不一致。**（推测：Claude 没有拿规范原文核对。）** Cursor 可以对照 Solaar 源码确认后改正；如果确认不了，保持现状，并在 delivery 里说明。

### F5【不改，记录】`probe-logitech` 只探测找到的第一个罗技 `0xFF00` 接口

- `main.swift:159`。现在只有一个接收器，没有影响。以后用户同时接上有线 GPW3 或多个接收器时，M2 统一处理多设备。

## 5. 交付记录的准确性

- 改动清单、命令、探测结果都和 Claude 的复跑一致。
- 「`-plugin-path` 是必需的」这一条被实测反驳了，见 F2。
- 偏离 spec 第 2 条（每个功能额外调一次 `IRoot.getFeature` 读版本号）：调用的都是白名单内的只读命令，实测和 IFeatureSet 返回的结果一致。**接受。**

## 6. 建议写入 PLAN 的实测事实（等用户同意后再写）

- 打开罗技 `0xFF00` 接口不需要「输入监控」权限（macOS 27.2.1）。
- GPW3 = `PRO X 2`，配对在 Lightspeed 接收器 `0xC54D` 的 devIdx `0x01`，协议 HID++ 4.2。接收器本身是 HID++ 1.0。
- 电量用 `0x1004` v5（idx `0x06`），DPI 用 `0x2202` v0（idx `0x09`），回报率用 `0x8061`（idx `0x0C`），板载配置用 `0x8100` v0（idx `0x0D`）。**M2 的 DPI 设置要注意板载配置模式（`0x8100`）的影响。**
- 鼠标休眠时 ping 会超时，动一下鼠标就能恢复响应。

## 7. 结论

M1 的验收标准全部通过，功能可用，实际运行过程中没有发出任何写命令。建议 Cursor 先修 **F1、F2、F3**（F4 可选），再做验收。F1 关系到 M2 的安全性，**必须在进入 M2 之前修好**。

---

## 8. 复核裁决（Claude，针对 `tasks/M1_recheck_r1.md`）

复核者：Antigravity，派发 `ctx_56265937909c`，模型 Gemini 4 Argon (Medium)。核对依据：`acp-server-*-23658.log` 里有 `Switching model in session b6996a1e… to: Gemini 4 Argon (Medium)`，会话库 `gen_metadata` 里也是这个模型。这次是 structured 模式，没有 `/context` 可读，所以**上下文用量无法读取**，按任务次数记：这个对话已完成 1 次。

越界核对：复核前对项目内全部文件做了 sha256 快照（不含 `.git`、`.build`、`.DS_Store`）。复核后逐个比对，全部一致；`git status` 只多出 `tasks/M1_recheck_r1.md`；HEAD 仍是 `451862a`。**Antigravity 只写了 recheck 文件。**

| 意见 | 裁决 | 理由与依据 |
|---|---|---|
| 第 1–3 节、第 6 节确认 | 采纳 | 和 Claude 实测一致。Antigravity 还查了 libratbag，确认 `0x8100` 的 fn1 是 SetOnboardMode，F1 里那条推测由此得到外部资料印证（仍然没有在设备上实测，也不会去实测） |
| F1 补充：① 静态不变量 `featureID==0x0000 ⇔ featIdx==0x00` 放在 codec 层；② 动态表忽略 `featureIndex==0x00`；③ 非 `0x0000` 的功能不能映射到 index 0 | **采纳** | 对照源码成立：`IRoot.getFeature` 的响应里只有 `[index, type, version]`，不回显查询的 featureID，设备不支持时 index 为 0（规范原文由 Antigravity 引用）。不加这几条，表会被污染，请求会被错发给 IRoot。静态检查放在 codec 层，不影响现有的纯函数编码测试 |
| S1（与 F1 同源） | 采纳，并入 F1 | 另外加一条：动态表**只登记白名单里的 featureID**，作为第二道防线 |
| F2 及根因（`--build-system native` 下才会缺 Testing 模块） | 采纳 | Claude 实测：去掉 flag 后，用全新构建目录跑通过。根因是 Antigravity 实测的结论（native 下退出码 1），Claude 没有复测，这一点不影响修改要求 |
| F3 补充：`getCount` 失败也要体现；退出码 0 改为「至少成功读到 1 项」 | 采纳 | 对照源码 `main.swift:193`，改了之后如果把失败项也放进 `features`，就会误判为成功，补充成立 |
| F4：规范原文 bit4=`0x10` manufacturing_deactivatable，bit3=`0x08` compliance_deactivatable；代码里 `0x04` 被误标为 MANUFACTURING | **采纳，从「可选」升为「必改」** | Claude 读 `HIDPPFeatureTable.swift:129-131` 确认 `0x04` 确实标错了，这一点 r1 漏掉了，**r1 的 F4 描述据此更正**。Solaar 里没有收录这两个位，所以修改指令直接给出位定义 |
| 第 5 节补充：`getFeatureID` 响应的 `payload[3]` 就是版本号，额外的 32 次 `IRoot.getFeature` 可以省掉 | **采纳** | Claude 在 verbose 日志里实测：`0x0003` → `…00 03 00 07`（v7），`0x0005` → `…00 05 00 05`（v5），`0x0001` → `…00 01 00 02`（v2），都和 `IRoot.getFeature` 返回的一致。r1 里「接受偏离」这一条据此更正为「改用 `payload[3]`」：能少发 32 条报文，也让 F1 的动态表不会登记非白名单功能 |
| S2：长报文 `0xFF` 错误没有校验长度；短报文不认 `0xFF` | 采纳（低） | 对照源码 `HIDPPCodec.swift:194-209` 成立，修改成本很低 |
| S3：`CLIParser` 放在 executable target 里，没法写单元测试 | 部分采纳：M1 不改，留到 M2 | Antigravity 自己也认为它不违反 spec、M1 不必改。M2 会增加子命令，到时候把解析器挪进可测试的 target |
| F5 | 维持「不改，记录」 | 双方一致 |

**分歧项：无。** 不需要第 2 轮复核。

## 9. 交用户审批的修改清单（审批通过后发给 Cursor）

1. **F1 白名单绑定 featIdx**（必改）
   - codec 层的静态不变量：`featureID==0x0000 ⇔ featIdx==0x00`，违反就抛新的错误类型 `featureIndexMismatch`；
   - `HIDPPClient` 按 devIdx 维护「featureID → featIdx」表：只能由它自己发出的 `IRoot.getFeature`（featIdx 0、fn0）的成功响应来填；查询的 featureID 从 `params.0/1` 取；只有 `payload[0] != 0`、并且 featureID 在白名单内时才登记；同一个 devIdx 重新 ping 时清空这张表；
   - 发送 featureID 不是 `0x0000` 的请求时，featIdx 必须和表里的值一致，否则拒绝发送；
   - 单元测试至少覆盖：静态伪造被拒绝、动态未解析或不一致被拒绝、index 0 不登记、非白名单功能不登记、正常探测路径（mock 端到端）仍然通过。
2. **版本号改从 `getFeatureID` 的 `payload[3]` 读**（必改），删掉每个功能额外的 `IRoot.getFeature` 调用。`payload` 不足 4 字节时版本记为空。
3. **F2** 删掉 `-plugin-path` unsafeFlags，用全新构建目录验证 `swift test` 通过，并在 delivery r2 里更正原来的说法。
4. **F3** 失败项记录 index 和错误原因；`queryFeature(0x0001)` 和 `getCount` 失败也要输出；汇总里加「已读 n / 共 count」；退出码 0 改为至少成功读到 1 项。
5. **F4** 改正标志位：`0x80` OBSOLETE、`0x40` SW_HIDDEN、`0x20` ENG_HIDDEN、`0x10` MANUFACTURING_DEACTIVATABLE、`0x08` COMPLIANCE_DEACTIVATABLE、`0x04`/`0x02`/`0x01` 记为 `BIT_0x..`（依据 Logitech `x0000 root v2` 规范，Solaar 里没有收录）。
6. **S2** `0x11` 报文先校验满 20 字节再解析；`0x10` 短报文也要识别 `0xFF` 的 HID++ 2.0 错误。

M1 不改：F5、S3（都在 M2 处理）。

修改完成后，Claude 做验收：比对 `git status` 加 diff 和这份清单，复跑 build、test、list、dump 和 probe（probe 时鼠标要醒着），用 verbose 日志确认 TX 报文从 77 条降到大约 45 条，并且全部在白名单内。结果写进 `M1_review_r2.md`。验收这一步不再做复核。
