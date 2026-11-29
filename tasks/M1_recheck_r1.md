# M1 复核 r1（Antigravity）

- 复核对象：`tasks/M1_review_r1.md`（Claude 对 Cursor 交付 `tasks/M1_delivery_r1.md` 的第一轮审查）
- 复核环境：CLT Swift 6.4.2（`Apple Swift version 6.4.2 (swiftlang-6.4.2.1.9 clang-2100.4.1.1)`，`arm64-apple-macosx27.2.0`）
- 临时目录与构建产物隔离：所有构建、测试、运行与实验副本均在 `/tmp/minamouse_recheck/` 下执行（`--scratch-path /tmp/minamouse_recheck/build`），未修改项目内任何受保护文件或源码。

---

## 逐条意见

| 条目 | 判断 | 证据 | 建议 |
|---|---|---|---|
| **第 1 节：越界检查**<br>（受保护文件 sha256、改动范围、git 操作、Cursor 上下文用量） | **同意** | 实测 `shasum -a 256`：`Docs/PLAN.md`（`c19b12da...`）、`Docs/WORKFLOW.md`（`bb7acce6...`）、`.gitignore`（`bd2dfdb4...`）、`README.md`（`da7574bc...`）、`tasks/M1_dispatch.md`（`4fa21e16...`）完好；`git log -n 1` 仍为 `451862a M0：项目基线`；`git status --short -uall --ignored` 新增文件均在 `M1_dispatch.md` 第 3 节允许范围内（注：`Sources/**` 实际为 9 个文件，`Tests/**` 为 1 个文件）。 | 确认无越界；后续合入前注意不要把本地残留的 `.build/` 或 `.DS_Store` 混入暂存区。 |
| **第 2 节：验收标准复跑（1–6）** | **同意** | 用 `--scratch-path /tmp/minamouse_recheck/build` 逐条复跑：<br>1. `swift build` / `swift test` 均退出码 `0`（11 个测试全过，仅 2 条 CLT 固有 `ld: warning: search path ... not found`）；<br>2. `list` 正确列出 `Logitech - USB Receiver`（`0x046D:0xC54D`，`LocationID: 0x00130000`）的 3 个接口及 `0xFF00:0x0001`；<br>3. `dump-descriptors --out /tmp/minamouse_recheck/descriptors` 生成 3 个非空描述符 JSON（83B / 123B / 54B）；<br>4. `probe-logitech --verbose` 退出码 `0`；<br>5. 禁用 API（`kIOHIDReportTypeFeature`、`IOHIDRequestAccess`、`kIOHIDOptionsTypeSeizeDevice`）全库搜索 0 匹配；<br>6. 范围与哈希核对通过。 | 验收标准 1–6 的实测结果与 Claude 完全一致。 |
| **第 3 节：真机探测结果** | **同意** | 实测 `swift run --scratch-path /tmp/minamouse_recheck/build minamouse-cli probe-logitech --verbose`（鼠标唤醒状态，退出码 `0`）：<br>- `IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)` 返回 `unknown [raw=2]`，`IOHIDDeviceOpen(kIOHIDOptionsTypeNone)` 返回 `0x00000000 (kIOReturnSuccess)`；<br>- `devIdx 0xFF` 返回 `10 FF 8F 00 1A 01 00`（`0x01 ERR_INVALID_SUBID`）；<br>- `devIdx 0x01` 返回 HID++ 4.2（`11 01 00 1A 04 02 AA ...`），设备名 `PRO X 2`（Mouse），32 项功能（`0x01`–`0x20`），含 `0x1004` v5（idx `0x06`）、`0x2202` v0（idx `0x09`）、`0x8061` v0（idx `0x0C`）、`0x8100` v0（idx `0x0D`）；<br>- `devIdx 0x02`–`0x06` 返回 `0x08 ERR_UNKNOWN_DEVICE`；<br>- 全部 77 条 TX 报文核对无误：featIdx `0x00`（fn0 34 条、fn1 7 条）、featIdx `0x01`（fn0 1 条、fn1 32 条）、featIdx `0x03`（fn0/1/2 各 1 条），全部为白名单只读命令。 | 另外经查阅 `libratbag`（`src/hidpp20.c`）与 OpenLogi 的 `0x8100` 文档，确认 Claude 在 F1 中提到的「`0x8100`（GPW3 上位于 featIdx `0x0D`）的 fn1 是 `setOnboardMode`」这一推测**属实**（fn0=`GetOnboardProfilesInfo`，fn1=`SetOnboardMode`，fn2=`IsOnboardMode`）。 |
| **F1【建议修改，中】**<br>白名单只检查调用方声明的 `featureID`，没有和实际发送的 `featIdx` 绑定 | **部分同意**<br>（同意绕过成立且必须在进 M2 前修好；但 Claude 给出的修改要求有 2 处不充分，且需注意不要误伤无状态编解码测试） | **1. 绕过成立（事实）**：`HIDPPCodec.swift:142-159` 与 `LogitechProber.swift:23-25` 中，`HIDPPWhitelist.validate` 只检查 `request.featureID`，而 `encodeShortRequest` 把未校验的 `request.featIdx` 直接写入报文 byte 2。攻击/误用构造 `HIDPPRequest(devIdx: 1, featIdx: 0x0D, featureID: 0x0000, function: 1)` 即可绕过白名单向 featIdx `0x0D`（`0x8100`）发送 fn1。<br>**2. 修改要求是否充分（发现 2 个缺口）**：<br>① **自动填表条件过宽，存在表污染漏洞**：`IRoot.getFeature`（`featIdx == 0x00, fn == 0`）的响应 payload 只含 `[featureIndex, typeFlags, version]`，**不回显所查的 `featureID`**；所查 `featureID` 放在请求参数的 `params.0`（MSB）和 `params.1`（LSB）里。如果 `HIDPPClient.sendRequest` 在收到任何 `IRoot.getFeature` 响应时都不加限制地把 `(params 里的 featureID) → response[0]` 写入映射表，那么设备如果在查询一个**非白名单功能**（或该设备不支持的功能）时返回异常数据，或者在 `LogitechProber.swift:170` 遍历 32 个功能调 `IRoot.getFeature` 时，映射表会被填入非白名单 featureID；更重要的是，当设备不支持某功能时 `IRoot.getFeature` 返回 `featureIndex == 0x00`（见 `LogitechProber.swift:142,197`），若不拦截 `featureIndex == 0x00` 就写入映射表，该 `featureID` 会被映射到 `featIdx 0x00`（IRoot），导致后续对该 `featureID` 的调用实际发往 `IRoot`！<br>② **`encodeShortRequest` 仍是 public 绕过口，且 `HIDPPRequest` 冗余字段未收口**：如果只在 `HIDPPClient` 维护映射表，而 `HIDPPRequest` 仍允许外部任意同时传入 `featIdx` 和 `featureID`，或者外部直接调 `HIDPPCodec.encodeShortRequest` + `transport.sendAndReceive`，不一致风险依然存在。<br>**3. 是否会误伤正常路径**：<br>- 正常真机探测路径（`LogitechProber.probeSingleDevice`）：先 ping（`featureID: 0x0000, featIdx: 0x00`），再 `queryFeature(0x0001)` 得到 `fsIdx` 后调 `0x0001`，再 `queryFeature(0x0005)` 得到 `nameIdx` 后调 `0x0005`。只要 `HIDPPClient` 在成功执行 `IRoot.getFeature` 且返回的 `featureIndex != 0` 时自动登记 `(devIdx, queriedFeatureID) -> featureIndex`，正常探测路径**完全不会被误伤**。<br>- 但对现有单元测试 `MinaMouseCoreTests.swift:52-61`（`testEncodeShortRequest`）：该测试直接静态调用 `HIDPPCodec.encodeShortRequest(HIDPPRequest(devIdx: 0x02, featIdx: 0x02, featureID: 0x0001, ...))`，没有经过 `HIDPPClient`。因此**状态表检查必须放在 `HIDPPClient.sendRequest` 中**，同时在 `HIDPPCodec.encodeShortRequest` 中做静态不变量校验（`featureID == 0x0000` `<=>` `featIdx == 0x00`），这样既不误伤纯函数编码测试，又能堵住静态伪造 `featureID: 0x0000` 却填非零 `featIdx` 的绕过。 | 建议在 Claude 修改要求基础上补齐以下 3 条约束：<br>1. **静态不变量（放在 `HIDPPCodec.encodeShortRequest` 和 `HIDPPClient.sendRequest`）**：当 `featureID == 0x0000` 时，`featIdx` 必须为 `0x00`；当 `featureID != 0x0000` 时，`featIdx` **不得**为 `0x00`（因为 index 0 永远是 `IRoot`）。违反即抛 `HIDPPError.featureIndexMismatch`。<br>2. **动态绑定表（放在 `HIDPPClient`）**：`HIDPPClient` 按 `devIdx` 维护 `[UInt8: [UInt16: UInt8]]` 映射表。当 `sendRequest` 发送 `featureID == 0x0000, featIdx == 0x00, function == 0`（`IRoot.getFeature`）并收到成功响应时，从 `request.params.0/1` 解析出 `queriedFeatureID`（要求 `params.2 == 0x00`），且**仅当返回的 `payload[0] != 0x00`（即设备确实支持该功能）时**，才记录 `table[devIdx][queriedFeatureID] = payload[0]`；当该 `devIdx` 重新 ping（或离线）时清空该 `devIdx` 的旧缓存。<br>3. 发送 `featureID != 0x0000` 的请求时，`HIDPPClient.sendRequest` 必须校验 `table[devIdx][request.featureID] == request.featIdx`，未解析或不匹配一律抛错拒绝发送。 |
| **F2【建议修改，低】**<br>`Package.swift` 里的 `-plugin-path` unsafeFlags 是多余的 | **同意** | 在 `/tmp/minamouse_recheck/f2_exp` 复制源码并彻底删掉 `Package.swift` 中的 `swiftSettings: [.unsafeFlags(["-plugin-path", ...])]`，指定全新构建目录 `--scratch-path /tmp/minamouse_recheck/f2_exp/build_default` 运行 `swift test`：**退出码 `0`，11 个测试全部通过**。<br>同时查明了 Cursor 产生误解的**真实根因（事实）**：在 Swift 6.4.2 中，默认构建系统（`swiftbuild`）编译 `Package.swift` 或测试时会自动注入 `-plugin-path /Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing`；只有显式传已废弃的 `--build-system native` 时才会报 `error: no such module 'Testing'`（退出码 `1`）。因此裸跑默认的 `swift test` 完全不需要该 `unsafeFlags`。 | 同意删除 `Package.swift` 中的 `swiftSettings: [.unsafeFlags(...)]`，并在 delivery r2 中更正说明。 |
| **F3【建议修改，低】**<br>功能表里有项目读取失败时，结果中看不出来 | **部分同意**<br>（同意问题存在且应记录失败项；建议同时覆盖 `getCount` 失败与退出码 0 判定口径） | `LogitechProber.swift:164-168` 中 `getFeatureID(i)` 失败确实被静默 `continue`；此外 `:137-153` 中如果 `queryFeature(0x0001)` 或 `IFeatureSet.getCount` 失败，整个 `features` 数组也是空的，输出同样看不出原因。<br>另外需注意连锁影响：若按 Claude 要求把失败项也放进 परिणाम（例如作为带错误信息的 `HIDPPFeatureEntry` 或单独列表），`main.swift:193` 目前用 `!$0.features.isEmpty` 判断退出码 `0` vs `3`，以及 `LogitechProber.swift:303-309` 的 `buildSummary` 会遍历 `features`。如果失败占位项直接塞进 `features` 且 `featureID` 填 `0`，当所有项都读取失败时 `features` 仍非空，会导致退出码误判为 `0`。 | 同意把读取失败的 index 和错误原因写进结果，并在汇总里输出「功能表完整性：已读 n / 共 count 项」。建议补充约束：在 `HIDPPDeviceProbeResult` 中增加 `featureCount: Int?` 和失败记录（或在 `HIDPPFeatureEntry` 中明确区分成功/失败），且 `main.swift:193` 的 `hasFeatureTable` 必须以「至少成功读出 1 个有效功能项」为准，避免全部读取失败时误返退出码 `0`。 |
| **F4【可选】**<br>类型标志位 `0x10` 被命名为 `RESERVED_0x10`，bit4 应为 manufacturing deactivatable，bit3 为 compliance deactivatable | **同意**<br>（已查到 Logitech 官方规范原文与 Solaar 源码，**由推测升级为确认事实**） | **信息来源（一手原文 + 开源代码核查）**：<br>1. **Logitech 官方规范原文 `x0000 - root (Version 2)`**（Table 2 `getFeature() response packet format` 第 2 页，及第 5 页 ChangeLog *"Version 2: Adds deactivatable manufacturing / compliance features bits in feature Type bitmap"*，托管于 `hidpp` Rust crate 引用的文档 `https://drive.google.com/file/d/1ULmw9uJL8b8iwwUo5xjSS9F5Zvno-86y/view`，已下载至 `/tmp/minamouse_recheck/x0000_or_x0001_v2.pdf` 核对原文）：<br>   - **bit 7 (`0x80`)**: `obsl` (`obsolete`)<br>   - **bit 6 (`0x40`)**: `hidden` (`SW hidden`)<br>   - **bit 5 (`0x20`)**: `eng` (`engineering`, 2012 初版草案称为 *Reserved for Logitech internal use*)<br>   - **bit 4 (`0x10`)**: `manuf_deact` (**`manufacturing_deactivatable`**)<br>   - **bit 3 (`0x08`)**: `compl_deact` (**`compliance_deactivatable`**)<br>   - **bits 2..0 (`0x04..0x01`)**: `---`（未定义/保留）<br>2. **OpenLogi 文档与 `hidpp` crate (`src/feature/mod.rs:78-86`)**：同样定义 `manufacturing_deactivatable: value & (1 << 4) != 0`（`0x10`）、`compliance_deactivatable: value & (1 << 3) != 0`（`0x08`）。<br>3. **真机数据交叉印证**：本机 `PRO X 2` 功能表中，`0x1802 DEVICE_RESET`、`0x1803 GPIO_ACCESS`、`0x1861 BATTERY_LEVELS_CALIBRATION` 等工厂测试功能的 flags 均为 `0x70`（`0x40 | 0x20 | 0x10`，即 `hidden | engineering | manufacturing_deactivatable`），而 `0x1890 RF_TEST` 的 flags 为 `0x68`（`0x40 | 0x20 | 0x08`，即 `hidden | engineering | compliance_deactivatable`）。<br>4. **Solaar 源码注意**：实查 Solaar 最新 `lib/logitech_receiver/hidpp20_constants.py:243-249`，其 `FeatureFlag` **只定义了 3 个位**（`INTERNAL = 0x20`、`HIDDEN = 0x40`、`OBSOLETE = 0x80`），并未定义 `0x10` 和 `0x08`。因此 Claude 提示「Cursor 可以对照 Solaar 源码确认」在 Solaar 里会查不到 `0x10`/`0x08`。 | `HIDPPFeatureTable.swift:129-131` 当前把 `0x10` 写成了 `RESERVED_0x10`，把 `0x04` 错位写成了 `MANUFACTURING_DEACTIVATABLE`（整体右移错位了半档）。建议直接按 Logitech `x0000 - root v2` 规范原文修正：<br>- `0x10` → `"MANUFACTURING_DEACTIVATABLE"`<br>- `0x08` → `"COMPLIANCE_DEACTIVATABLE"`<br>- `0x04` → `"BIT_0x04"`（或 `"RESERVED_0x04"`）<br>并提醒 Cursor 不要去 Solaar 查这两个 bit（Solaar 未收录 bit4/bit3），直接以 `x0000 - root v2` 规范为准。 |
| **F5【不改，记录】**<br>`probe-logitech` 只探测找到的第一个罗技 `0xFF00` 接口 | **同意** | `main.swift:143,158-160` 确实只取 `candidates.first`。本机仅有一个 `0x046D:0xC54D` 接收器，M1 阶段不阻塞，留到 M2 处理多罗技设备合理。 | 维持「不改，记录」。 |
| **第 5 节：交付记录的准确性**<br>（含接受偏离 spec 第 2 条：对每个功能额外调一次 `IRoot.getFeature` 读版本号） | **部分同意** | 实测 `probe-logitech-verbose.txt` 第 11–22 行：本机 `PRO X 2` 的 `IFeatureSet`（`0x0001`）是 v2，其 `fn1 getFeatureID(i)` 返回的 payload 第 4 字节（`payload[3]`）**本身就已经包含了准确的功能版本号**（例如 `0x0003` 返回 `11 01 01 1A 00 03 00 07 ...`，`payload[3] == 0x07`；`0x1004` 返回 `11 01 01 1A 10 04 00 05 ...`，`payload[3] == 0x05`），与 `IRoot.getFeature` 返回的版本完全相同。<br>Cursor 在 `HIDPPCodec.decodeFeatureID`（`HIDPPCodec.swift:256-267`）中只取了前 3 字节而丢弃了 `payload[3]`，再对 32 个功能逐个发 `IRoot.getFeature`（多发了 32 条 USB 请求），虽全部在白名单内且只读安全，但在无线鼠标上会使探测耗时和通信量翻倍，且若与 F1 的「`IRoot.getFeature` 自动填表」结合，会把全部 32 个功能（含非白名单功能）都填进 `HIDPPClient` 的地址表。 | M1 可接受其只读安全性；但建议顺手让 `decodeFeatureID` 在 `payload.count >= 4` 时直接解析 `payload[3]`，或注意在修 F1 时限制 `HIDPPClient` 只缓存白名单允许的 `featureID`（或全部缓存但在发送时仍先过 `HIDPPWhitelist.validate`）。 |
| **第 6 节：建议写入 PLAN 的实测事实** | **同意** | 四条实测事实（`0xFF00` 无需输入监控权限、`PRO X 2` 在 `0xC54D` devIdx `0x01` 跑 HID++ 4.2 且接收器为 HID++ 1.0、关键功能 ID 与 index 映射及 `0x8100` 对 DPI 的影响、休眠时 ping 超时移动唤醒）均与本轮真机复跑结果及 `outputs/M1/*` 原始日志 100% 吻合。 | 同意在用户批准后写入 `Docs/PLAN.md`（注：交付记录第 98 行关于 CLT 必须配 `-plugin-path` 的建议已被 F2 反驳，Claude 已正确将其排除在第 6 节之外）。 |

---

## 补充发现

以下为复核源码与实测过程中发现的 Claude 未在 `M1_review_r1.md` 中指出的问题，按严重度排列：

### S1【中，安全性 / F1 关联】`HIDPPCodec.decodeGetFeature` 未过滤 `featureIndex == 0x00`（未找到功能），且 `LogitechProber` 对全部 32 个功能调用了 `IRoot.getFeature`

- **属性**：**事实**（对照源码 `HIDPPCodec.swift:238-247`、`LogitechProber.swift:142,169-175,197` 及 Logitech `x0000 - root` 规范原文）
- **证据**：
  1. 根据 Logitech `x0000 - root` 规范第 1 页：`featureIndex`: *"The value 0 indicates the feature was not found. Non-root features will start with index value 1."*
  2. 当前 `LogitechProber.swift:142` 和 `:197` 虽然写了 `featureSetInfo.featureIndex != 0` 的判断，但在修 F1 时，如果按照 Claude 的要求「`HIDPPClient` 按 devIdx 维护一张 `featureID → featIdx` 表，由它自己发出的 `IRoot.getFeature` 响应来填」：
     - 若某设备不支持 `0x0005`（或某功能），`IRoot.getFeature(0x0005)` 会正常返回成功报文，其 `payload[0]`（即 `featureIndex`）为 `0x00`；
     - 若 `HIDPPClient` 没有检查 `payload[0] != 0x00` 就填入 `table[0x0005] = 0x00`，后续调用 `HIDPPRequest(devIdx: 1, featIdx: 0x00, featureID: 0x0005, function: 1)` 就会通过校验，把原本发给 `IDeviceName` 的请求发给 `featIdx 0x00`（`IRoot`）！
  3. 同时，`LogitechProber.swift:170` 在遍历功能表时对设备上的全部 32 个功能（包括 `0x8100 ONBOARD_PROFILES`、`0x1802 DEVICE_RESET`、`0x1E22 SPI_DIRECT_ACCESS` 等危险功能）都调用了 `IRoot.getFeature`。虽然 `sendRequest` 第一步有 `HIDPPWhitelist.validate`，但 `HIDPPClient` 的 `featureID → featIdx` 表如果只允许登记白名单内的 `featureID`（且 `featureIndex != 0`），能实现双层纵深防御。
- **严重度**：中（直接影响 F1 修复的正确性与安全性）
- **建议**：在 F1 的修改要求中明确：`HIDPPClient` 解析 `IRoot.getFeature` 响应填表时，**必须忽略 `featureIndex == 0x00` 的响应**，且对于非 `0x0000` 的 `featureID` 永远不允许映射到 `featIdx == 0x00`。

### S2【低，协议边界】`HIDPPCodec.matchResponse` 对长报文（`0x11`）的 `0xFF` 错误响应允许 `< 20` 字节的截断包通过

- **属性**：**事实**（对照源码 `HIDPPCodec.swift:194-213` 与 spec 5.3.2）
- **证据**：
  - Spec 5.3.2 规定：「长报文：`[0x11, devIdx, featIdx, (fn<<4)|swid, p0…p15]`，共 20 字节。」
  - 在 `HIDPPCodec.swift:194-209` 中，`case longReportID:` 先检查 `guard bytes.count >= 6 else { return nil }`，随后直接处理 `if bytes[2] == hidpp20ErrorFeatIdx`，直到第 209 行处理正常响应时才检查 `guard bytes.count >= longReportLength`（20 字节）。
  - 这意味着一个长度仅为 6~19 字节的畸形 `0x11` 报文如果 byte 2 是 `0xFF`，会被当作合法的 HID++ 2.0 错误响应匹配成功。此外，虽然 HID++ 2.0 规范中 `0xFF` 错误通常走短报文或长报文，但如果设备以短报文（`0x10, devIdx, 0xFF, ...`）返回 HID++ 2.0 错误，当前 `case shortReportID:`（`:174-192`）只识别 `0x8F` 不识别 `0xFF`。
- **严重度**：低（真机所有 `0x11` 报文均为完整 20 字节，但协议解码严谨性有瑕疵）
- **建议**：在 `case longReportID:` 入口统一要求 `guard bytes.count >= longReportLength`（20 字节）；可选在 `case shortReportID:` 中也兼容 `bytes[2] == hidpp20ErrorFeatIdx`（或保持 spec 5.3.2 的约定）。

### S3【低，可测试性 / Spec 5.4】`CLIParser` 位于 executable target 且未编写单元测试，且 `minamouse-cli` 对缺少子命令的报错同样打印整屏帮助

- **属性**：**事实**（对照源码 `Sources/minamouse-cli/CLIParser.swift` 与 `Tests/MinaMouseCoreTests/MinaMouseCoreTests.swift`）
- **证据**：
  - Spec 5.4 要求：「参数解析手写；`--help` 要列出所有子命令和参数；不认识的参数要报错，退出码 64。」
  - `CLIParser.swift` 放在了 `Sources/minamouse-cli/`（executable target）中，而非 `MinaMouseCore`，因此 `MinaMouseCoreTests` 无法直接对 `CLIParser.parse` 进行单元测试（目前 11 个单元测试中没有覆盖 CLI 参数解析）。
  - 实测命令行行为符合 spec（未知参数 `--bogus`、缺少 `--out` 均返回退出码 `64`），此项不违反 spec，仅作为后续 M2 扩展子命令时的架构建议。
- **严重度**：低（不违反 spec，无需在 M1 强制移动文件）

---

## 运行过的命令

> 所有命令运行环境均为：**CLT Swift 6.4.2**（`Apple Swift version 6.4.2 (swiftlang-6.4.2.1.9 clang-2100.4.1.1)`，`Target: arm64-apple-macosx27.2.0`）。所有构建产物与临时文件均位于 `/tmp/minamouse_recheck/`。

| 命令 | 环境 | 退出码 | 输出摘要 |
|---|---|---|---|
| `git status --short -uall --ignored && git log -n 3 --oneline && shasum -a 256 Docs/PLAN.md Docs/WORKFLOW.md .gitignore README.md tasks/M1_dispatch.md` | CLT Swift 6.4.2 | 0 | HEAD 为 `451862a`；5 个受保护文件 sha256 与基线一致；新增文件均在 spec 允许范围内 |
| `swift build --scratch-path /tmp/minamouse_recheck/build` | CLT Swift 6.4.2 | 0 | `Build complete! (12.93秒)`，无编译错误，仅 2 条 CLT 固有 `ld: warning: search path ... not found` |
| `swift test --scratch-path /tmp/minamouse_recheck/build` | CLT Swift 6.4.2 | 0 | `Test run with 11 tests in 1 suite passed after 0.001 seconds.` |
| `swift run --scratch-path /tmp/minamouse_recheck/build minamouse-cli list` | CLT Swift 6.4.2 | 0 | 列出 `[1] Logitech - USB Receiver`（`0x046D:0xC54D`，LocationID `0x00130000`）及其 3 个接口（含 `0xFF00:0x0001`，In/Out/Feature = `20 / 20 / 1`） |
| `swift run --scratch-path /tmp/minamouse_recheck/build minamouse-cli dump-descriptors --out /tmp/minamouse_recheck/descriptors` | CLT Swift 6.4.2 | 0 | 写出 3 个 JSON 文件（`046d_c54d_00130000_0001_0002.json` 977B、`..._0001_0006.json` 1177B、`..._ff00_0001.json` 932B） |
| `swift run --scratch-path /tmp/minamouse_recheck/build minamouse-cli probe-logitech --verbose` | CLT Swift 6.4.2 | 0 | 鼠标在线响应：`devIdx 0xFF` 为 HID++ 1.0（`0x01 ERR_INVALID_SUBID`），`devIdx 0x01` 为 HID++ 4.2 `PRO X 2`（32 项功能，电量 `0x1004`、DPI `0x2202`、板载配置 `0x8100`），`0x02..0x06` 为 `0x08 ERR_UNKNOWN_DEVICE`；共 77 条只读 TX 报文 |
| `swift test --package-path /tmp/minamouse_recheck/f2_exp --scratch-path /tmp/minamouse_recheck/f2_exp/build_default`（去掉 `Package.swift` 中 `-plugin-path` 后的副本） | CLT Swift 6.4.2 | 0 | 全新构建目录从零编译并运行 11 个测试全部通过（14.15s），证实默认 `swift test` 下 `-plugin-path` 确属多余 |
| `swift test --package-path /tmp/minamouse_recheck/f2_exp --scratch-path /tmp/minamouse_recheck/f2_exp/build_native --build-system native` | CLT Swift 6.4.2 | 1 | 报 `error: no such module 'Testing'`，定位了 Cursor 误以为需要 `-plugin-path` 的原因（仅在已废弃的 `--build-system native` 下才会缺路径，默认构建系统已自带该 `-plugin-path`） |

---

## 总体结论

1. **Claude 的第一轮审查结论整体扎实、准确**：越界检查、6 项验收标准复跑、真机 77 条报文只读核对、F1 白名单绕过隐患、F2 `-plugin-path` 冗余实测反驳、F3 功能表失败项静默跳过、F5 单接口记录以及第 6 节拟写入 PLAN 的实测事实均得到复核确认。
2. **三点关键补充建议（供 Claude 裁决并纳入修改指令）**：
   - **针对 F1（重要）**：Claude 提出的「`HIDPPClient` 用自己发出的 `IRoot.getFeature` 响应填 `featureID → featIdx` 表」必须补上两个边界条件：① **当 `IRoot.getFeature` 返回 `featureIndex == 0x00`（代表设备不支持该功能）时绝不能写入映射表**，且非 `0x0000` 的 `featureID` 永远不允许使用 `featIdx == 0x00`（见补充发现 **S1**）；② 在 `HIDPPCodec.encodeShortRequest` 中也加上静态不变量检查（`featureID == 0x0000 <=> featIdx == 0x00`），这样既不破坏 `testEncodeShortRequest` 纯函数测试，又能防止绕过 `HIDPPClient` 静态伪造 `featureID: 0x0000`。
   - **针对 F3（细节）**：记录读取失败的功能项时，需确保 `main.swift:193` 的退出码判定（`0` vs `3`）仍以「至少成功读出 1 个有效功能项」为准，避免全部功能读取失败时因存在失败占位项而误返退出码 `0`。
   - **针对 F4（已查明规范原文，由推测转为事实）**：已查到 Logitech 官方 `x0000 - root (Version 2)` 规范 PDF 原文（Table 2 & ChangeLog），确认 `featureType` 的 **bit 4 (`0x10`) 是 `manufacturing_deactivatable`**，**bit 3 (`0x08`) 是 `compliance_deactivatable`**，bits 2..0 未定义；同时查明 Solaar 源码并未收录 bit4/bit3，请直接在修改指令中给出这两个位定义，以免 Cursor 查 Solaar 无果而保留错误的 `0x04 = MANUFACTURING_DEACTIVATABLE`。
