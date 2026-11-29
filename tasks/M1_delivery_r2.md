# M1 交付 r2

## 改动文件清单

- `Package.swift`：移除 `MinaMouseCoreTests` target 的 `swiftSettings: [.unsafeFlags(["-plugin-path", ...])]`（修改项 3）。
- `Sources/MinaMouseCore/Model/ProbeModels.swift`：新增 `HIDPPFeatureReadFailure`；在 `HIDPPDeviceProbeResult` 增加 `expectedFeatureCount`、`featureTableError`、`featureFailures`；在 `HIDPPDeviceSummary` 增加 `featureCountRead`、`featureCountTotal`、`featureTableError`（修改项 4）。
- `Sources/MinaMouseCore/Logitech/HIDPPFeatureTable.swift`：按 Logitech `x0000 root v2` 规范修正 `typeFlagDescriptions`：`0x10` 为 `MANUFACTURING_DEACTIVATABLE`，`0x08` 为 `COMPLIANCE_DEACTIVATABLE`，`0x04`/`0x02`/`0x01` 为 `BIT_0x04`/`BIT_0x02`/`BIT_0x01`（修改项 5）。
- `Sources/MinaMouseCore/Logitech/HIDPPCodec.swift`：新增 `HIDPPError.featureIndexMismatch` 与 `HIDPPWhitelist.allowedFeatureIDs`；在 `encodeShortRequest` 与 `validateStaticFeatureIndexInvariant` 强制校验 `featureID == 0x0000 ⇔ featIdx == 0x00`；`decodeFeatureID` 从 `payload[3]` 读取 `version`（不足 4 字节为 `nil`）；`matchResponse` 统一先校验 `0x11` 长报文满 20 字节再解析（含 `0xFF` 错误），并让 `0x10` 短报文同时识别 `0xFF` 的 HID++ 2.0 错误（修改项 1、2、6）。
- `Sources/MinaMouseCore/Logitech/LogitechProber.swift`：`HIDPPClient` 维护 `[devIdx: [featureID: featIdx]]` 动态绑定表（仅接受白名单内非 `0x0000` 功能且返回 index 非 0 的 `IRoot.getFeature` 成功响应，并在重新 ping 时清空该 `devIdx` 的绑定）；`sendRequest` 在发送前校验绑定一致；`LogitechProber` 删除每项功能的额外 `IRoot.getFeature` 调用改用 `payload[3]` 版本号，并显式记录 `queryFeature(0x0001)`、`getCount` 及单项 `getFeatureID(i)` 的失败原因（修改项 1、2、4）。
- `Sources/minamouse-cli/main.swift`：文本输出按 index 顺序显示功能项及 `<读取失败: ...>`、`queryFeature(0x0001)`/`getCount` 失败提示，并在汇总打印「功能表完整性：已读 n / 共 count 项」；退出码 `0` 仍严格要求 `status == .hidpp20 && !features.isEmpty`（仅成功读出至少 1 个有效功能项才算成功）（修改项 4）。
- `Tests/MinaMouseCoreTests/MinaMouseCoreTests.swift`：更新并新增单元测试至 13 个，覆盖静态/动态 `featIdx` 绑定、payload[3] 版本解析、修正后的类型标志位、功能表部分/全部失败记录、以及 `0x11` 截断包与 `0x10` `0xFF` 错误边界（修改项 1、2、4、5、6）。
- `outputs/M1/r2_*.txt`、`outputs/M1/r2_descriptors/*.json`：r2 验证命令完整输出（已被 `.gitignore` 忽略，不入 git）。

## 运行过的命令

> 所有命令运行环境均为：CLT Swift 6.4.2（`Apple Swift version 6.4.2`，`arm64-apple-macosx27.2.0`）。

| 命令 | 环境 | 退出码 | 输出摘要 | 完整输出路径 |
|---|---|---|---|---|
| `rm -rf .build && swift test`（全新构建目录验证） | CLT Swift 6.4.2 | 0 | 去掉 `-plugin-path` 后从零构建测试，1 个 Suite 共 13 个测试全部通过（0.001s） | `outputs/M1/r2_test.txt` |
| `swift build` | CLT Swift 6.4.2 | 0 | 编译成功，无 error，仅 2 条 CLT 固有搜索路径 `ld: warning` | `outputs/M1/r2_build.txt` |
| `swift test` | CLT Swift 6.4.2 | 0 | 1 个 Suite 共 13 个测试全部通过（0.001s） | `outputs/M1/r2_test.txt` |
| `swift run minamouse-cli list` | CLT Swift 6.4.2 | 0 | 列出 `Logitech - USB Receiver`（`0x046D:0xC54D`，`0x00130000`）及其 3 个接口 | `outputs/M1/r2_list.txt` |
| `swift run minamouse-cli dump-descriptors --out outputs/M1/r2_descriptors` | CLT Swift 6.4.2 | 0 | 写出 3 个非空描述符 JSON（83B / 123B / 54B） | `outputs/M1/r2_dump.txt`、`outputs/M1/r2_descriptors/*.json` |
| `swift run minamouse-cli probe-logitech --verbose` | CLT Swift 6.4.2 | 3 | 本次探测时鼠标处于休眠/离线状态，7 个 devIdx 均返回 HID++ 1.0 错误，退出码 3（**需要用户动一下鼠标后复跑**） | `outputs/M1/r2_probe_verbose.txt` |
| `swift run minamouse-cli probe-logitech --json` | CLT Swift 6.4.2 | 3 | 鼠标处于休眠/离线状态，结构化 JSON 输出含 `featureFailures` 等新字段，退出码 3 | `outputs/M1/r2_probe_json.txt` |

### 编译链接 Warning 与合规检查

- 链接阶段仅余 CLT 固有搜索路径警告：
  - `ld: warning: search path '/Library/Developer/CommandLineTools/Developer/Library/Frameworks' not found`
  - `ld: warning: search path '/Library/Developer/CommandLineTools/Developer/usr/lib' not found`
- 禁用 API 全库检索（`kIOHIDReportTypeFeature`、`IOHIDRequestAccess`、`kIOHIDOptionsTypeSeizeDevice`）：0 匹配。
- 受保护文件（`.gitignore`、`README.md`、`Docs/PLAN.md`、`Docs/WORKFLOW.md`、`tasks/M1_dispatch.md`、`tasks/M1_delivery_r1.md`、`tasks/M1_review_r1.md`、`tasks/M1_recheck_r1.md`）sha256 全部未变；`git log -n 1` 仍为 `451862a M0：项目基线`。

## 真机探测结果摘要

- **本次运行状态**：鼠标当时处于休眠/未唤醒状态，退出码为 **3**（**需要用户动一下鼠标后复跑**，以验证唤醒状态下 TX 由 77 条降至 45 条）。
- **权限与接口打开**：`IOHIDCheckAccess(kIOHIDRequestTypeListenEvent)` = `unknown (kIOHIDAccessTypeUnknown) [raw=2]`；`IOHIDDeviceOpen(kIOHIDOptionsTypeNone)` = `0x00000000 (kIOReturnSuccess)`。
- **TX 总数与按 `featIdx`/`fn` 分类统计（来自 `outputs/M1/r2_probe_verbose.txt`）**：
  - **TX 总数**：**7 条**。
  - 分类统计：全部 7 条均为 `featIdx = 0x00`（`IRoot`）、`fn = 1`（`getProtocolVersion` ping），分别发往 `0xFF`（1 条）、`0x01`–`0x06`（各 1 条）。
  - 响应：`0xFF` 返回 `10 FF 8F 00 1A 01 00`（`0x01 ERR_INVALID_SUBID`）；`0x01`–`0x06` 返回 `10 01..06 8F 00 1A 08 00`（`0x08 ERR_UNKNOWN_DEVICE`）。
- **Mock 唤醒路径报文数验证**：在 `testMockLogitechProbeFlow`（4 个功能）中 TX 降为 18 条（去掉了 4 次额外 `IRoot.getFeature`）；对应 GPW3（32 个功能）唤醒状态下，预期 TX 将从 r1 的 77 条降为 **45 条**（`0xFF` ping 1 条 + `0x01` 的 ping 1 条 / `getFeature(0x0001)` 1 条 / `getCount` 1 条 / `getFeatureID` 32 条 / `getFeature(0x0005)` 1 条 / `0x0005` fn0·fn1·fn2 3 条 + `0x02..0x06` ping 5 条 = 45 条）。

## 偏离 spec 的地方及原因

- 无。r1 中 `Package.swift` 添加 `-plugin-path` `unsafeFlags` 的偏离已彻底移除；更正 r1 的错误说法：CLT Swift 6.4.2 仅在显式使用 `--build-system native` 时缺少 `Testing` 模块，默认构建系统（`swiftbuild`）自带插件路径，无需在 `Package.swift` 中配置 `-plugin-path`。

## 未完成或存疑的点

1. **GPW3 唤醒态真机复跑**：本次 r2 验收时鼠标未处于唤醒状态（`probe-logitech` 返回退出码 `3`），**需要用户动一下鼠标后由 Claude 复跑**，实测确认 TX 总数由 77 条降至 45 条及功能表/完整性输出。
2. **CLT 6.4.2 `swiftbuild` 偶发插件未加载现象**：去掉 `-plugin-path` 后在某次 `rm -rf .build` 首次测试时 `swiftbuild` 曾偶发报 `plugin for module 'TestingMacros' not found`，随后在同一目录及全新 `--scratch-path` 下连续多次运行 `swift build` 与 `swift test` 均正常通过（退出码 `0`）。推测为 CLT 6.4.2 默认构建服务的偶发竞争问题，已确认包配置本身无需任何 `unsafeFlags`。

## 第 1–6 项修改说明与测试覆盖对照

| 修改项 | 修改内容 | 覆盖测试（`Tests/MinaMouseCoreTests/MinaMouseCoreTests.swift`） |
|---|---|---|
| **1. 白名单绑定 `featIdx`** | ① `HIDPPCodec.validateStaticFeatureIndexInvariant` 并在 `encodeShortRequest` 和 `HIDPPClient.sendRequest` 中强制 `featureID == 0x0000 ⇔ featIdx == 0x00`，否则抛 `HIDPPError.featureIndexMismatch`；② `HIDPPClient` 维护 `[devIdx: [featureID: featIdx]]`，仅由自己发出的 `IRoot.getFeature`（`featIdx 0x00, fn 0`）成功响应且 `payload[0] != 0`、`queriedFeatureID != 0x0000` 且在白名单内时登记，并在重新 ping（`fn 1`）时清空该 `devIdx` 表；③ 非 `0x0000` 请求发送前校验 `table[devIdx][featureID] == featIdx` | `testFeatureIndexBindingEnforcement`（静态伪造 `0x0000`/`0x0D`、非 `0x0000`/`0x00`、未解析 `featureID`、错配 `featIdx`、`index == 0` 不登记、非白名单 `0x8100` 不登记、重 ping 清空缓存、正常解析后放行）+ `testMockLogitechProbeFlow` |
| **2. 版本号从 `payload[3]` 读取** | `HIDPPCodec.decodeFeatureID` 在 `payload.count >= 4` 时读取 `payload[3]` 作为 `version`（不足 4 字节为 `nil`）；删除 `LogitechProber` 对每个功能额外调用 `IRoot.getFeature` 的逻辑 | `testDecodeFeatureIDAndTypeFlags`（3 字节返回 `nil`，4 字节真机样例 `0x0003` 返回 `v7`）+ `testMockLogitechProbeFlow`（校验 `version == 5` 及总 TX=18 条，无多余 `IRoot.getFeature`） |
| **3. 删掉 `-plugin-path` `unsafeFlags`** | 删除 `Package.swift` 中 `MinaMouseCoreTests` 的 `swiftSettings: [.unsafeFlags(...)]` | 实测 `rm -rf .build && swift test` 退出码 `0`，13/13 测试通过（`outputs/M1/r2_test.txt`） |
| **4. 功能表失败可见性与完整性** | 新增 `HIDPPFeatureReadFailure`、`expectedFeatureCount`、`featureTableError`；`queryFeature(0x0001)`、`getCount` 及单个 `getFeatureID(i)` 失败均记录原因并在文本与 JSON 输出；汇总输出「功能表完整性：已读 n / 共 count 项」；退出码 0 仅当 `features` 非空（至少 1 项有效功能） | `testFeatureTableFailuresRecorded`（验证部分项超时/HID++2.0 错误均写入 `featureFailures` 且不计入 `features`、`featureCountRead=1`/`featureCountTotal=3`，以及 `getCount` 失败写入 `featureTableError` 且 `features.isEmpty`） |
| **5. 修正类型标志位名称** | `HIDPPFeatureTable.typeFlagDescriptions` 改为 `0x10 -> MANUFACTURING_DEACTIVATABLE`、`0x08 -> COMPLIANCE_DEACTIVATABLE`、`0x04 -> BIT_0x04` | `testDecodeFeatureIDAndTypeFlags`（验证 `0x70`、`0x68` 真机标志组合及 `0x04` 为 `BIT_0x04`） |
| **6. 报文解析边界** | `HIDPPCodec.matchResponse` 对 `0x11` 长报文在入口统一校验 `bytes.count >= 20`（含 `0xFF` 错误）；对 `0x10` 短报文同时识别 `bytes[2] == 0xFF` 的 HID++ 2.0 错误 | `testErrorResponseDecoding`（验证 7 字节截断 `0x11` `0xFF` 包返回 `nil`、完整 20 字节 `0x11` `0xFF` 包正常解码、7 字节 `0x10` `0xFF` 包识别为 `.hidpp20Error`） |
