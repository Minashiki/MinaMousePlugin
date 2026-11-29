# M1 审查 r2：修改验收（Claude）

- 验收对象：Cursor 的 `ctx_316715dfd6bd`（与 `ctx_706485671b40` 是同一个对话，Gemini 4 Hydrogen High），交付记录为 `tasks/M1_delivery_r2.md`。
- 依据：`tasks/M1_review_r1.md` 第 9 节中经用户审批的修改清单。
- 环境：CLT Swift 6.4.2。构建、测试一律放在 scratchpad 里做（用 `--scratch-path` 或副本目录），不写入项目目录。
- 本阶段不做 Antigravity 复核（WORKFLOW 第 2 节第 7 步）。

## 1. 越界检查

| 项 | 结果 |
|---|---|
| 受保护文件 sha256（PLAN、WORKFLOW、`.gitignore`、README、dispatch、delivery_r1、review_r1、recheck_r1） | 全部 OK |
| 改动范围 | 改了 7 个文件：`Package.swift`、`HIDPPCodec`、`HIDPPFeatureTable`、`LogitechProber`、`ProbeModels`、`main.swift`、测试文件；新增 `tasks/M1_delivery_r2.md`；另外 `outputs/M1/` 下有新文件（已被 ignore）。都在允许范围内 |
| git | HEAD 仍为 `451862a`，没有新提交 |
| Cursor 上下文用量 | **74.8%**（状态栏：`Gemini 4 Hydrogen 300K High · 74.8% · 13 files edited`），这个对话已完成 2 次任务。**超过 65%，按 WORKFLOW 第 4 节，后续任务必须换新对话** |

## 2. 逐项验收

| # | 修改项 | 结果 | 依据 |
|---|---|---|---|
| 1 | 白名单与 featIdx 绑定 | ✅ | 静态检查：`HIDPPCodec.validateStaticFeatureIndexInvariant` 在 `encodeShortRequest` 中调用，规则是 `featureID==0x0000` 当且仅当 `featIdx==0x00`。动态检查：`HIDPPClient.featureIndexTable` 只从自己发出的 `IRoot.getFeature` 成功响应里登记，且要求 `payload[0]!=0`、查询的 ID 不是 `0x0000`、并且在 `allowedFeatureIDs` 里；ping 时清空该 devIdx 的表。发送时 featIdx 不一致或尚未解析，抛 `featureIndexMismatch`。有专门的测试（"Feature index binding rejects …"） |
| 2 | 版本号改从 `payload[3]` 读 | ✅ | `decodeFeatureID` 在 `count>=4` 时读出 version；每个功能额外发的 `IRoot.getFeature` 已删除。真机上 `0x0003` 为 v7、`0x1004` 为 v5，和 r1 一致 |
| 3 | 删除 `-plugin-path` | ❌ **这条修改本身是错的，见第 3 节** | 去掉之后 `swift test` 时过时不过 |
| 4 | 功能表读取失败要显示出来 | ✅ | 失败项单独放进 `featureFailures`，不混进 `features`；`getFeature(0x0001)` 和 `getCount` 的失败写进 `featureTableError`。汇总里显示「已读 32 / 共 32 项」。退出码 0 的判定（`main.swift:193`）只统计成功项。有专门的测试（"Feature table partial and full read failures …"） |
| 5 | 类型标志位命名 | ✅ | `0x10` 为 MANUFACTURING_DEACTIVATABLE，`0x08` 为 COMPLIANCE_DEACTIVATABLE，`0x04`、`0x02`、`0x01` 为 `BIT_0x..`。真机上 `0x70` 和 `0x68` 显示正确 |
| 6 | 解析边界 | ✅ | `0x11` 报文在任何解析之前先检查长度满 20 字节；`0x10` 报文也能识别 `0xFF` 错误 |

**真机复跑**（`probe-logitech --verbose`，鼠标处于唤醒状态）：退出码 0；`PRO X 2`，HID++ 4.2；功能表 32/32；**发出 45 条报文**（r1 是 77 条，减少的 32 条正是去掉的逐项 `getFeature`）。这 45 条的分布：

- featIdx `0x00`：fn0 共 2 条，fn1 共 7 条；
- featIdx `0x01`：fn0 共 1 条，fn1 共 32 条；
- featIdx `0x03`：fn0、fn1、fn2 各 1 条。

全部在白名单内，**没有发出任何写命令**。

其他检查：`swift build` 退出码 0；`list` 退出码 0；`dump-descriptors` 退出码 0，生成 3 个文件；未知参数退出码 64；没有出现任何禁用 API。

## 3. 更正：r1 的 F2 结论错误，`-plugin-path` 必须保留

**r1 当时的结论**：「去掉 `-plugin-path` 后 `swift test` 也能通过，这个 flag 是多余的。」Claude 和 Antigravity 当时各只跑了 1 次，都恰好通过了。**这条结论作废。**

**本次实测**（都在 scratchpad 的副本目录中，每次运行前 `rm -rf .build`）：

| 代码 | flag | 结果 |
|---|---|---|
| r1 代码，同一个目录连跑 6 次 | 无 | **通过 2 次，失败 4 次**，报错为 `plugin for module 'TestingMacros' not found` |
| r1 代码，连跑 6 次 | 有 `-plugin-path` | **6/6 通过** |
| r2 代码，连跑 3 次 | 有 `-plugin-path` | **3/3 通过**（13 个测试） |
| r2 代码（就是现在仓库里的 `Package.swift`），A/B/C 三种跑法各 1 次 | 无 | 3/3 失败 |

- 失败时编译命令行中**完全没有**插件路径参数，说明 SwiftPM 没有稳定地自动注入这个路径。
- 测试期间没有其他 swift 进程同时运行，排除了并发干扰。
- 原因推测是 CLT 6.4.2 默认构建系统存在竞争问题（**推测**）。不管原因是什么，结论都一样：**不加这个 flag，`swift test` 在本机上不稳定**。
- Cursor 在 r1 加这个 flag 是对的。r2 的交付记录（第 53 行）其实已经观察到了偶发失败，但仍然得出「不需要 flag」的结论，这一点不成立。Antigravity 关于「只有 `--build-system native` 时才会缺插件」的根因分析，也被本次结果否定。

**要做的修改**：在 `Package.swift` 测试 target 中恢复
`swiftSettings: [.unsafeFlags(["-plugin-path", "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"])]`，
然后连续 3 次 `rm -rf .build && swift test`，都必须通过。

## 4. 结论

修改项 1、2、4、5、6 验收通过。修改项 3 需要撤回，恢复 flag。这一点改变了用户已审批的结论，**需要用户重新审批**。另外，Cursor 当前对话的用量已超过 65%，执行方式需要用户来定。

## 5. 用户决定与执行结果（2026-11-30）

- 用户选择「Claude 直接改」，属于 WORKFLOW 第 2 节的例外，只适用于这一行。Claude 在 `Package.swift` 的测试 target 中恢复了 `-plugin-path` unsafeFlags，并加了注释说明原因。
- 验证：连续 3 次 `rm -rf <scratch> && swift test --scratch-path <scratch>`，**3/3 通过，每次 13 个测试**。`swift build` 退出码 0。
- 修改项 1–6 的最终状态：1、2、4、5、6 通过；3 按第 3 节撤回，以恢复 flag 为最终状态。

**M1 验收通过。**
