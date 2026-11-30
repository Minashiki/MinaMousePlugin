import Foundation
import Testing
@testable import MinaMouseCore

private final class MockHIDTransport: HIDPPReportTransport {
    private let responder: ([UInt8]) -> [[UInt8]]
    private(set) var sentPackets: [[UInt8]] = []

    init(responder: @escaping ([UInt8]) -> [[UInt8]]) {
        self.responder = responder
    }

    func sendAndReceive(
        requestBytes: [UInt8],
        timeoutMs: Int,
        verboseLog: ((String) -> Void)?,
        matcher: ([UInt8]) -> HIDPPMatchedResponse?
    ) throws -> HIDPPMatchedResponse {
        sentPackets.append(requestBytes)
        verboseLog?("TX: \(HexFormat.spacedHex(requestBytes))")
        let candidates = responder(requestBytes)
        for packet in candidates {
            if let matched = matcher(packet) {
                verboseLog?("RX (matched): \(HexFormat.spacedHex(packet))")
                return matched
            } else {
                verboseLog?("RX (ignored): \(HexFormat.spacedHex(packet))")
            }
        }
        throw HIDPPError.timeout
    }
}

@Suite("MinaMouseCore HID++ & Descriptor Tests")
struct MinaMouseCoreTests {
    // 1. 短报文请求的编码（devIdx、featIdx、fn、swid、参数位置）
    @Test("Short request encoding places devIdx, featIdx, fn|swid, and params at exact indices")
    func testEncodeShortRequest() throws {
        // 构造样例：IRoot (0x0000) fn1 getProtocolVersion, devIdx=0x01, swid=0x0A, params=(0x00, 0x00, 0xAA)
        let req = HIDPPRequest(
            devIdx: 0x01,
            featIdx: 0x00,
            featureID: 0x0000,
            function: 1,
            swid: 0x0A,
            params: (0x00, 0x00, 0xAA)
        )
        let bytes = try HIDPPCodec.encodeShortRequest(req)
        #expect(bytes == [0x10, 0x01, 0x00, 0x1A, 0x00, 0x00, 0xAA])

        // 构造样例：IFeatureSet (0x0001) fn1 getFeatureID(index=3) at featIdx=0x02, swid=0x0B
        let req2 = HIDPPRequest(
            devIdx: 0x02,
            featIdx: 0x02,
            featureID: 0x0001,
            function: 1,
            swid: 0x0B,
            params: (0x03, 0x00, 0x00)
        )
        let bytes2 = try HIDPPCodec.encodeShortRequest(req2)
        #expect(bytes2 == [0x10, 0x02, 0x02, 0x1B, 0x03, 0x00, 0x00])
    }

    // 2. 短报文、长报文响应的解码，以及按 swid、fn 匹配的逻辑
    @Test("Short and long response matching respects devIdx, featIdx, fn, swid and ignores notifications/DJ")
    func testMatchShortAndLongResponses() {
        // 构造样例：短报文响应 (7 bytes)
        let shortResp: [UInt8] = [0x10, 0x01, 0x02, 0x1A, 0x22, 0x02, 0x00]
        let matchedShort = HIDPPCodec.matchResponse(
            shortResp,
            expectedDevIdx: 0x01,
            expectedFeatIdx: 0x02,
            expectedFunction: 1,
            expectedSWID: 0x0A
        )
        #expect(matchedShort == .success(kind: .short, payload: [0x22, 0x02, 0x00]))

        // 构造样例：长报文响应 (20 bytes)
        let longResp: [UInt8] = [
            0x11, 0x01, 0x04, 0x1A,
            0x50, 0x52, 0x4F, 0x20, 0x58, 0x20, 0x53, 0x55,
            0x50, 0x45, 0x52, 0x4C, 0x49, 0x47, 0x48, 0x54,
        ]
        let matchedLong = HIDPPCodec.matchResponse(
            longResp,
            expectedDevIdx: 0x01,
            expectedFeatIdx: 0x04,
            expectedFunction: 1,
            expectedSWID: 0x0A
        )
        #expect(matchedLong == .success(kind: .long, payload: Array(longResp[4..<20])))

        // 构造样例：设备主动通知 (swid=0) 应被忽略
        let notification: [UInt8] = [0x10, 0x01, 0x02, 0x10, 0x22, 0x02, 0x00]
        #expect(HIDPPCodec.matchResponse(
            notification,
            expectedDevIdx: 0x01,
            expectedFeatIdx: 0x02,
            expectedFunction: 1,
            expectedSWID: 0x0A
        ) == nil)

        // 构造样例：不同 function 应被忽略
        let wrongFn: [UInt8] = [0x10, 0x01, 0x02, 0x0A, 0x05, 0x00, 0x00]
        #expect(HIDPPCodec.matchResponse(
            wrongFn,
            expectedDevIdx: 0x01,
            expectedFeatIdx: 0x02,
            expectedFunction: 1,
            expectedSWID: 0x0A
        ) == nil)

        // 构造样例：DJ 报文 (0x20 开头) 应被忽略
        let djPacket: [UInt8] = [0x20, 0x01, 0x42, 0x00, 0x00, 0x00, 0x00]
        #expect(HIDPPCodec.matchResponse(
            djPacket,
            expectedDevIdx: 0x01,
            expectedFeatIdx: 0x42,
            expectedFunction: 0,
            expectedSWID: 0x0A
        ) == nil)
    }

    // 3. 识别 HID++ 1.0 (0x8F) 和 2.0 (0xFF) 错误并转成错误码名字
    @Test("HID++ 1.0 (0x8F) and 2.0 (0xFF) error responses are decoded with error names")
    func testErrorResponseDecoding() {
        // 构造样例：HID++ 1.0 错误 (0x8F)，ERR_RESOURCE_ERROR (0x09)
        let err10: [UInt8] = [0x10, 0x02, 0x8F, 0x00, 0x1A, 0x09, 0x00]
        let matched10 = HIDPPCodec.matchResponse(
            err10,
            expectedDevIdx: 0x02,
            expectedFeatIdx: 0x00,
            expectedFunction: 1,
            expectedSWID: 0x0A
        )
        #expect(matched10 == .hidpp10Error(code: 0x09, name: "ERR_RESOURCE_ERROR"))

        // 构造样例：HID++ 1.0 错误，ERR_INVALID_SUBID (0x01)
        let err10SubID: [UInt8] = [0x10, 0xFF, 0x8F, 0x00, 0x1A, 0x01, 0x00]
        let matched10Sub = HIDPPCodec.matchResponse(
            err10SubID,
            expectedDevIdx: 0xFF,
            expectedFeatIdx: 0x00,
            expectedFunction: 1,
            expectedSWID: 0x0A
        )
        #expect(matched10Sub == .hidpp10Error(code: 0x01, name: "ERR_INVALID_SUBID"))

        // 构造样例：HID++ 2.0 错误 (0xFF)，INVALID_ARGUMENT (0x02)
        var err20 = [UInt8](repeating: 0, count: 20)
        err20[0] = 0x11
        err20[1] = 0x01
        err20[2] = 0xFF
        err20[3] = 0x01
        err20[4] = 0x1A
        err20[5] = 0x02
        let matched20 = HIDPPCodec.matchResponse(
            err20,
            expectedDevIdx: 0x01,
            expectedFeatIdx: 0x01,
            expectedFunction: 1,
            expectedSWID: 0x0A
        )
        #expect(matched20 == .hidpp20Error(code: 0x02, name: "INVALID_ARGUMENT"))

        // 构造样例：未知错误码返回十六进制字符串
        #expect(HIDPPErrorNames.hidpp10ErrorName(0x7E) == "0x7E")
        #expect(HIDPPErrorNames.hidpp20ErrorName(0x5A) == "0x5A")

        // 构造样例：短报文 (0x10) 也应识别 HID++ 2.0 错误 (0xFF)
        let shortErr20: [UInt8] = [0x10, 0x01, 0xFF, 0x03, 0x1A, 0x07, 0x00]
        let matchedShort20 = HIDPPCodec.matchResponse(
            shortErr20,
            expectedDevIdx: 0x01,
            expectedFeatIdx: 0x03,
            expectedFunction: 1,
            expectedSWID: 0x0A
        )
        #expect(matchedShort20 == .hidpp20Error(code: 0x07, name: "INVALID_FUNCTION_ID"))

        // 构造样例：截断的长报文 (0x11, 仅 7 字节 < 20 字节) 即使含 0xFF 也应被丢弃 (返回 nil)
        let truncatedLongErr20: [UInt8] = [0x11, 0x01, 0xFF, 0x01, 0x1A, 0x02, 0x00]
        #expect(HIDPPCodec.matchResponse(
            truncatedLongErr20,
            expectedDevIdx: 0x01,
            expectedFeatIdx: 0x01,
            expectedFunction: 1,
            expectedSWID: 0x0A
        ) == nil)
    }

    // 4. 解析 getProtocolVersion 响应
    @Test("Decode getProtocolVersion response and verify ping byte echo")
    func testDecodeProtocolVersion() throws {
        // 构造样例：协议版本 4.5，回显 pingByte = 0xAA
        let version = try HIDPPCodec.decodeProtocolVersion(
            payload: [0x04, 0x05, 0xAA],
            expectedPingByte: 0xAA
        )
        #expect(version.major == 4)
        #expect(version.minor == 5)
        #expect(version.pingByte == 0xAA)
        #expect(version.pingMatched == true)

        // 构造样例：pingByte 不匹配
        let mismatch = try HIDPPCodec.decodeProtocolVersion(
            payload: [0x04, 0x02, 0x55],
            expectedPingByte: 0xAA
        )
        #expect(mismatch.pingMatched == false)
    }

    // 5. 解析 getFeatureID 响应，包括类型标志位与 payload[3] 版本号
    @Test("Decode getFeatureID response including feature ID, type flags, and version")
    func testDecodeFeatureIDAndTypeFlags() throws {
        // 构造样例：3 字节短响应 (无 version) -> version 为 nil；flags=0xC0 (OBSOLETE | SW_HIDDEN)
        let decoded3 = try HIDPPCodec.decodeFeatureID(index: 7, payload: [0x22, 0x02, 0xC0])
        #expect(decoded3.index == 7)
        #expect(decoded3.featureID == 0x2202)
        #expect(decoded3.typeFlags == 0xC0)
        #expect(decoded3.version == nil)
        #expect(HIDPPFeatureTable.name(for: decoded3.featureID) == "EXTENDED_ADJUSTABLE_DPI")
        let flagNames = HIDPPFeatureTable.typeFlagDescriptions(decoded3.typeFlags)
        #expect(flagNames.contains("OBSOLETE"))
        #expect(flagNames.contains("SW_HIDDEN"))
        #expect(!flagNames.contains("ENG_HIDDEN"))

        // 真机样例：0x0003 DEVICE_FW_VERSION, flags=0x00, version=0x07 (来自 payload[3])
        let decoded4 = try HIDPPCodec.decodeFeatureID(index: 2, payload: [0x00, 0x03, 0x00, 0x07])
        #expect(decoded4.featureID == 0x0003)
        #expect(decoded4.version == 7)

        // 真机样例：flags=0x70 (SW_HIDDEN | ENG_HIDDEN | MANUFACTURING_DEACTIVATABLE)
        let flags70 = HIDPPFeatureTable.typeFlagDescriptions(0x70)
        #expect(flags70 == ["SW_HIDDEN", "ENG_HIDDEN", "MANUFACTURING_DEACTIVATABLE"])

        // 真机样例：flags=0x68 (SW_HIDDEN | ENG_HIDDEN | COMPLIANCE_DEACTIVATABLE)
        let flags68 = HIDPPFeatureTable.typeFlagDescriptions(0x68)
        #expect(flags68 == ["SW_HIDDEN", "ENG_HIDDEN", "COMPLIANCE_DEACTIVATABLE"])

        // 构造样例：flags=0x04 为保留位 BIT_0x04，不应误标为 MANUFACTURING_DEACTIVATABLE
        let flags04 = HIDPPFeatureTable.typeFlagDescriptions(0x04)
        #expect(flags04 == ["BIT_0x04"])
    }

    // 6. 设备名分段拼接：长度非 16 整数倍以及末尾有 0x00 填充
    @Test("Assemble multi-chunk device name with non-16-multiple length and 0x00 padding")
    func testAssembleDeviceName() {
        // 构造样例：名称 "PRO X SUPERLIGHT 2" (长度 18)，外加末尾 0x00 填充，分两段长报文返回
        let expectedLen = 20 // 假设设备报告 20 字节含 2 字节尾部的 0x00 填充
        let chunk1 = Array("PRO X SUPERLIGHT".utf8) // 16 bytes
        let chunk2: [UInt8] = Array(" 2".utf8) + [UInt8](repeating: 0x00, count: 14) // 16 bytes

        var buffer: [UInt8] = []
        let r1 = HIDPPCodec.appendDeviceNameChunk(payload: chunk1, into: &buffer, expectedLength: expectedLen)
        #expect(r1.bytesAdded == 16)
        #expect(r1.reachedNullTerminator == false)

        let r2 = HIDPPCodec.appendDeviceNameChunk(payload: chunk2, into: &buffer, expectedLength: expectedLen)
        #expect(r2.bytesAdded == 2)
        #expect(r2.reachedNullTerminator == true)

        let assembled = HIDPPCodec.finalizeDeviceName(buffer)
        #expect(assembled == "PRO X SUPERLIGHT 2")

        // 构造样例：长度 5 的短名（如 "G502X"），单次 16 字节响应带 0x00 填充
        var shortBuf: [UInt8] = []
        let shortChunk: [UInt8] = Array("G502X".utf8) + [UInt8](repeating: 0x00, count: 11)
        let rShort = HIDPPCodec.appendDeviceNameChunk(payload: shortChunk, into: &shortBuf, expectedLength: 5)
        #expect(rShort.bytesAdded == 5)
        #expect(rShort.reachedNullTerminator == false)
        #expect(HIDPPCodec.finalizeDeviceName(shortBuf) == "G502X")
    }

    // 7. 白名单：M2 表内的请求放行，表外的抛错
    @Test("Whitelist permits the M2 command table and rejects commands outside it")
    func testWhitelistEnforcement() throws {
        for entry in HIDPPWhitelist.entries {
            try HIDPPWhitelist.validate(featureID: entry.featureID, function: entry.function)
        }
        #expect(HIDPPWhitelist.entry(featureID: 0x2202, function: 6)?.access == .write)
        #expect(HIDPPWhitelist.entry(featureID: 0x8100, function: 12)?.access == .write)
        #expect(HIDPPWhitelist.entries.filter { $0.access == .write }.count == 2)

        // 不允许的请求：0x2201 fn2、0x8100 fn1、0x2202 fn3、0x1004 fn2
        #expect(throws: HIDPPError.disallowedCommand(featureID: 0x2201, function: 2)) {
            try HIDPPWhitelist.validate(featureID: 0x2201, function: 2)
        }
        #expect(throws: HIDPPError.disallowedCommand(featureID: 0x8100, function: 1)) {
            try HIDPPWhitelist.validate(featureID: 0x8100, function: 1)
        }
        #expect(throws: HIDPPError.disallowedCommand(featureID: 0x2202, function: 3)) {
            try HIDPPWhitelist.validate(featureID: 0x2202, function: 3)
        }
        #expect(throws: HIDPPError.disallowedCommand(featureID: 0x1004, function: 2)) {
            try HIDPPWhitelist.validate(featureID: 0x1004, function: 2)
        }
        #expect(throws: HIDPPError.disallowedCommand(featureID: 0x1004, function: 0)) {
            try HIDPPWhitelist.validate(featureID: 0x1004, function: 0)
        }
        #expect(throws: HIDPPError.disallowedCommand(featureID: 0x2202, function: 0)) {
            try HIDPPWhitelist.validate(featureID: 0x2202, function: 0)
        }
        #expect(HIDPPWhitelist.entries.contains { $0.featureID == 0x1004 && $0.function == 0 } == false)
        #expect(HIDPPWhitelist.entries.contains { $0.featureID == 0x2202 && $0.function == 0 } == false)
        #expect(HIDPPWhitelist.entries.count == 18)
        #expect(throws: HIDPPError.disallowedCommand(featureID: 0x2201, function: 2)) {
            _ = try HIDPPCodec.encodeShortRequest(
                HIDPPRequest(devIdx: 0x01, featIdx: 0x05, featureID: 0x2201, function: 2)
            )
        }

        // 确保 HIDPPClient 单一发送入口也会在发送前拦截并抛错（不调用 transport）
        let transport = MockHIDTransport { _ in [] }
        let client = HIDPPClient(transport: transport)
        #expect(throws: HIDPPError.disallowedCommand(featureID: 0x2201, function: 2)) {
            _ = try client.sendRequest(
                HIDPPRequest(devIdx: 0x01, featIdx: 0x05, featureID: 0x2201, function: 2)
            )
        }
        #expect(transport.sentPackets.isEmpty)
    }

    // 7b. 白名单绑定 featIdx：静态不变量与动态绑定表校验
    @Test("Feature index binding rejects static forgery, unresolved/mismatched indices, index 0, and non-whitelist entries")
    func testFeatureIndexBindingEnforcement() throws {
        // 1) 静态伪造：声明 featureID=0x0000 但 featIdx=0x0D（绕过写入 0x8100）必须在 codec 与 client 层均被拒绝
        let forgedRoot = HIDPPRequest(devIdx: 0x01, featIdx: 0x0D, featureID: 0x0000, function: 1)
        #expect(throws: HIDPPError.self) {
            _ = try HIDPPCodec.encodeShortRequest(forgedRoot)
        }

        // 静态不变量：非 0x0000 功能不能用 featIdx=0x00
        let forgedZeroIdx = HIDPPRequest(devIdx: 0x01, featIdx: 0x00, featureID: 0x0001, function: 0)
        #expect(throws: HIDPPError.self) {
            _ = try HIDPPCodec.encodeShortRequest(forgedZeroIdx)
        }

        let transport = MockHIDTransport { req in
            let devIdx = req[1]
            let featIdx = req[2]
            let fn = req[3] >> 4
            let swid = req[3] & 0x0F

            if featIdx == 0x00 && fn == 1 {
                return [[0x10, devIdx, 0x00, (1 << 4) | swid, 0x04, 0x02, req[6]]]
            }
            if featIdx == 0x00 && fn == 0 {
                let fid = (UInt16(req[4]) << 8) | UInt16(req[5])
                switch fid {
                case 0x0001: return [[0x10, devIdx, 0x00, swid, 0x02, 0x00, 0x02]] // resolved index = 0x02
                case 0x0005: return [[0x10, devIdx, 0x00, swid, 0x00, 0x00, 0x00]] // index 0 = unsupported
                case 0x8100: return [[0x10, devIdx, 0x00, swid, 0x0D, 0x00, 0x00]] // whitelisted feature, fn2 only
                case 0x8061: return [[0x10, devIdx, 0x00, swid, 0x0C, 0x00, 0x00]] // not in the whitelist
                default: return [[0x10, devIdx, 0x00, swid, 0x00, 0x00, 0x00]]
                }
            }
            if featIdx == 0x02 {
                return [[0x10, devIdx, 0x02, (fn << 4) | swid, 0x05, 0x00, 0x00]]
            }
            return []
        }

        let client = HIDPPClient(transport: transport)

        // client 层同样拦截静态伪造
        #expect(throws: HIDPPError.self) {
            _ = try client.sendRequest(forgedRoot)
        }
        #expect(transport.sentPackets.isEmpty)

        // 2) 未解析过的 featureID (0x0001) 被拒绝
        #expect(throws: HIDPPError.self) {
            _ = try client.sendRequest(
                HIDPPRequest(devIdx: 0x01, featIdx: 0x02, featureID: 0x0001, function: 0)
            )
        }
        #expect(transport.sentPackets.isEmpty)

        // 3) 先通过 IRoot.getFeature 解析 0x0001 -> 得到 0x02
        let getFsPayload = try client.sendRequest(
            HIDPPRequest(devIdx: 0x01, featIdx: 0x00, featureID: 0x0000, function: 0, params: (0x00, 0x01, 0x00))
        )
        #expect(getFsPayload[0] == 0x02)
        #expect(client.resolvedFeatureIndex(devIdx: 0x01, featureID: 0x0001) == 0x02)

        // 表里值对不上（传 0x03 而非 0x02）被拒绝，且未发出报文
        let txCountBeforeMismatch = transport.sentPackets.count
        #expect(throws: HIDPPError.self) {
            _ = try client.sendRequest(
                HIDPPRequest(devIdx: 0x01, featIdx: 0x03, featureID: 0x0001, function: 0)
            )
        }
        #expect(transport.sentPackets.count == txCountBeforeMismatch)

        // 正常路径：使用已解析的 0x02 放行
        let fsCount = try client.sendRequest(
            HIDPPRequest(devIdx: 0x01, featIdx: 0x02, featureID: 0x0001, function: 0)
        )
        #expect(fsCount[0] == 0x05)

        // 4) IRoot.getFeature 返回 index 0 (不支持 0x0005)：不登记，之后使用 0x0005 被拒绝
        let getNamePayload = try client.sendRequest(
            HIDPPRequest(devIdx: 0x01, featIdx: 0x00, featureID: 0x0000, function: 0, params: (0x00, 0x05, 0x00))
        )
        #expect(getNamePayload[0] == 0x00)
        #expect(client.resolvedFeatureIndex(devIdx: 0x01, featureID: 0x0005) == nil)
        #expect(throws: HIDPPError.self) {
            _ = try client.sendRequest(
                HIDPPRequest(devIdx: 0x01, featIdx: 0x03, featureID: 0x0005, function: 0)
            )
        }

        // 5) 非白名单功能 (0x8061) 即使 IRoot.getFeature 返回非零 index，也不应记入动态绑定表
        _ = try client.sendRequest(
            HIDPPRequest(devIdx: 0x01, featIdx: 0x00, featureID: 0x0000, function: 0, params: (0x80, 0x61, 0x00))
        )
        #expect(client.resolvedFeatureIndex(devIdx: 0x01, featureID: 0x8061) == nil)

        // 5b) 0x8100 在白名单内，getFeature 成功后登记 index；fn1 仍然拒绝且不发送
        _ = try client.sendRequest(
            HIDPPRequest(devIdx: 0x01, featIdx: 0x00, featureID: 0x0000, function: 0, params: (0x81, 0x00, 0x00))
        )
        #expect(client.resolvedFeatureIndex(devIdx: 0x01, featureID: 0x8100) == 0x0D)
        let txBeforeOnboardWrite = transport.sentPackets.count
        #expect(throws: HIDPPError.disallowedCommand(featureID: 0x8100, function: 1)) {
            _ = try client.sendRequest(
                HIDPPRequest(devIdx: 0x01, featIdx: 0x0D, featureID: 0x8100, function: 1, params: (0x02, 0, 0))
            )
        }
        #expect(transport.sentPackets.count == txBeforeOnboardWrite)

        // 6) 重新 ping (IRoot fn1) 应清空该 devIdx 的动态绑定表
        _ = try client.sendRequest(
            HIDPPRequest(devIdx: 0x01, featIdx: 0x00, featureID: 0x0000, function: 1, params: (0x00, 0x00, 0xAA))
        )
        #expect(client.resolvedFeatureIndex(devIdx: 0x01, featureID: 0x0001) == nil)
        #expect(throws: HIDPPError.self) {
            _ = try client.sendRequest(
                HIDPPRequest(devIdx: 0x01, featIdx: 0x02, featureID: 0x0001, function: 0)
            )
        }
    }

    // 8. dump-descriptors 的文件名生成规则和十六进制格式化
    @Test("Descriptor dump filename rule and hex formatting")
    func testDescriptorFilenameAndHexFormat() {
        let iface = HIDInterfaceInfo(
            vendorID: 0x046D,
            productID: 0xC54D,
            manufacturer: "Logitech",
            product: "USB Receiver",
            transport: "USB",
            locationID: 0x02114000,
            primaryUsagePage: 0xFF00,
            primaryUsage: 0x0001,
            deviceUsagePairs: [HIDUsagePair(usagePage: 0xFF00, usage: 0x0001)],
            maxInputReportSize: 20,
            maxOutputReportSize: 20,
            maxFeatureReportSize: 0,
            serialNumber: nil
        )
        let filename = DescriptorFormatting.filename(for: iface)
        #expect(filename == "046d_c54d_02114000_ff00_0001.json")

        let rawDescriptor = Data([0x06, 0x00, 0xFF, 0x09, 0x01, 0xA1, 0x01, 0xC0])
        let dump = HIDDescriptorDump(interface: iface, reportDescriptor: rawDescriptor)
        #expect(dump.reportDescriptorLength == 8)
        #expect(dump.reportDescriptorHex == "0600ff0901a101c0")
    }

    // 9. 补充：端到端 Mock 探测流程测试
    @Test("End-to-end mock probe produces feature table, device name, and summary")
    func testMockLogitechProbeFlow() {
        // 构造样例：模拟 devIdx 0xFF 返回 HID++ 1.0 错误，devIdx 0x01 返回完整 HID++ 2.0 鼠标，其余无响应
        let transport = MockHIDTransport { req in
            let devIdx = req[1]
            let featIdx = req[2]
            let fn = req[3] >> 4
            let swid = req[3] & 0x0F

            if devIdx == 0xFF {
                return [[0x10, 0xFF, 0x8F, featIdx, req[3], 0x01, 0x00]]
            }
            guard devIdx == 0x01 else {
                return []
            }

            // IRoot (featIdx 0x00)
            if featIdx == 0x00 && fn == 1 {
                // 先插一条忽略的通知报文 (swid=0) 和一条 DJ 报文，验证跳过逻辑
                return [
                    [0x20, 0x01, 0x42, 0x00, 0x00, 0x00, 0x00],
                    [0x10, 0x01, 0x00, 0x10, 0x00, 0x00, 0x00],
                    [0x10, 0x01, 0x00, (1 << 4) | swid, 0x04, 0x05, req[6]],
                ]
            }
            if featIdx == 0x00 && fn == 0 {
                let fid = (UInt16(req[4]) << 8) | UInt16(req[5])
                switch fid {
                case 0x0001: return [[0x10, 0x01, 0x00, swid, 0x01, 0x00, 0x02]]
                case 0x0005: return [[0x10, 0x01, 0x00, swid, 0x02, 0x00, 0x05]]
                default: return [[0x10, 0x01, 0x00, swid, 0x00, 0x00, 0x00]]
                }
            }
            // IFeatureSet (featIdx 0x01)
            if featIdx == 0x01 && fn == 0 {
                return [[0x10, 0x01, 0x01, swid, 0x04, 0x00, 0x00]] // count = 4
            }
            if featIdx == 0x01 && fn == 1 {
                func makeLongFeature(_ fidHi: UInt8, _ fidLo: UInt8, _ flags: UInt8, _ ver: UInt8) -> [UInt8] {
                    var pkt = [UInt8](repeating: 0, count: 20)
                    pkt[0] = 0x11
                    pkt[1] = 0x01
                    pkt[2] = 0x01
                    pkt[3] = (1 << 4) | swid
                    pkt[4] = fidHi
                    pkt[5] = fidLo
                    pkt[6] = flags
                    pkt[7] = ver
                    return pkt
                }
                switch req[4] {
                case 1: return [makeLongFeature(0x00, 0x05, 0x00, 0x05)]
                case 2: return [makeLongFeature(0x10, 0x04, 0x00, 0x05)]
                case 3: return [makeLongFeature(0x22, 0x02, 0x00, 0x00)]
                case 4: return [makeLongFeature(0x81, 0x00, 0x00, 0x00)]
                default: return []
                }
            }
            // IDeviceName (featIdx 0x02)
            if featIdx == 0x02 && fn == 0 {
                return [[0x10, 0x01, 0x02, swid, 0x12, 0x00, 0x00]] // 18 bytes
            }
            if featIdx == 0x02 && fn == 1 {
                if req[4] == 0 {
                    return [[0x11, 0x01, 0x02, (1 << 4) | swid] + Array("PRO X SUPERLIGHT".utf8)]
                } else {
                    return [[0x11, 0x01, 0x02, (1 << 4) | swid] + Array(" 2".utf8) + [UInt8](repeating: 0, count: 14)]
                }
            }
            if featIdx == 0x02 && fn == 2 {
                return [[0x10, 0x01, 0x02, (2 << 4) | swid, 0x03, 0x00, 0x00]] // Mouse
            }
            return []
        }

        let results = LogitechProber.probe(transport: transport, timeoutMs: 200)
        #expect(results.count == 7)
        #expect(results[0].devIdx == 0xFF)
        #expect(results[0].status == .hidpp10OrOffline)
        #expect(results[0].errorCode == 0x01)

        let mouse = results[1]
        #expect(mouse.devIdx == 0x01)
        #expect(mouse.status == .hidpp20)
        #expect(mouse.protocolVersion == "4.5")
        #expect(mouse.deviceName == "PRO X SUPERLIGHT 2")
        #expect(mouse.deviceType == "Mouse")
        #expect(mouse.expectedFeatureCount == 4)
        #expect(mouse.featureTableError == nil)
        #expect(mouse.features.count == 4)
        #expect(mouse.features[0].version == 5)
        #expect(mouse.features[1].version == 5)
        #expect(mouse.featureFailures.isEmpty)
        #expect(mouse.summary?.featureCountRead == 4)
        #expect(mouse.summary?.featureCountTotal == 4)
        #expect(mouse.summary?.batteryFeatures == ["0x1004 (UNIFIED_BATTERY)"])
        #expect(mouse.summary?.dpiFeatures == ["0x2202 (EXTENDED_ADJUSTABLE_DPI)"])
        #expect(mouse.summary?.supportsOnboardProfiles == true)
        // 验证不再对每个功能额外调一次 IRoot.getFeature：1(0xFF) + 12(0x01) + 5(0x02..0x06) = 18 条 TX
        #expect(transport.sentPackets.count == 18)
    }

    // 9b. 功能表部分项读取失败 & 全部读取失败的记录与汇总完整性
    @Test("Feature table partial and full read failures are recorded and not counted as valid features")
    func testFeatureTableFailuresRecorded() {
        // 构造样例：count=3，index 1 成功，index 2 超时失败，index 3 返回 HID++ 2.0 错误
        let partialTransport = MockHIDTransport { req in
            let devIdx = req[1]
            let featIdx = req[2]
            let fn = req[3] >> 4
            let swid = req[3] & 0x0F
            guard devIdx == 0x01 else { return [] }
            if featIdx == 0x00 && fn == 1 {
                return [[0x10, 0x01, 0x00, (1 << 4) | swid, 0x04, 0x02, req[6]]]
            }
            if featIdx == 0x00 && fn == 0 {
                let fid = (UInt16(req[4]) << 8) | UInt16(req[5])
                if fid == 0x0001 {
                    return [[0x10, 0x01, 0x00, swid, 0x01, 0x00, 0x02]]
                }
                return [[0x10, 0x01, 0x00, swid, 0x00, 0x00, 0x00]]
            }
            if featIdx == 0x01 && fn == 0 {
                return [[0x10, 0x01, 0x01, swid, 0x03, 0x00, 0x00]] // count = 3
            }
            if featIdx == 0x01 && fn == 1 {
                switch req[4] {
                case 1:
                    var pkt = [UInt8](repeating: 0, count: 20)
                    pkt[0] = 0x11; pkt[1] = 0x01; pkt[2] = 0x01; pkt[3] = (1 << 4) | swid
                    pkt[4] = 0x10; pkt[5] = 0x04; pkt[6] = 0x00; pkt[7] = 0x05
                    return [pkt]
                case 2:
                    return [] // timeout
                case 3:
                    var err = [UInt8](repeating: 0, count: 20)
                    err[0] = 0x11; err[1] = 0x01; err[2] = 0xFF; err[3] = 0x01
                    err[4] = (1 << 4) | swid; err[5] = 0x02 // INVALID_ARGUMENT
                    return [err]
                default:
                    return []
                }
            }
            return []
        }

        let partialResults = LogitechProber.probe(transport: partialTransport, timeoutMs: 50)
        let dev1 = partialResults[1]
        #expect(dev1.expectedFeatureCount == 3)
        #expect(dev1.features.count == 1)
        #expect(dev1.featureFailures.count == 2)
        #expect(dev1.featureFailures[0].index == 2)
        #expect(dev1.featureFailures[1].index == 3)
        #expect(dev1.featureFailures[1].error.contains("INVALID_ARGUMENT"))
        #expect(dev1.summary?.featureCountRead == 1)
        #expect(dev1.summary?.featureCountTotal == 3)

        // 构造样例：getCount 失败时应记录 featureTableError 且有效功能为空
        let countFailTransport = MockHIDTransport { req in
            let devIdx = req[1]
            let featIdx = req[2]
            let fn = req[3] >> 4
            let swid = req[3] & 0x0F
            guard devIdx == 0x01 else { return [] }
            if featIdx == 0x00 && fn == 1 {
                return [[0x10, 0x01, 0x00, (1 << 4) | swid, 0x04, 0x02, req[6]]]
            }
            if featIdx == 0x00 && fn == 0 {
                let fid = (UInt16(req[4]) << 8) | UInt16(req[5])
                if fid == 0x0001 {
                    return [[0x10, 0x01, 0x00, swid, 0x01, 0x00, 0x02]]
                }
                return [[0x10, 0x01, 0x00, swid, 0x00, 0x00, 0x00]]
            }
            return [] // getCount times out
        }
        let countFailResults = LogitechProber.probe(transport: countFailTransport, timeoutMs: 50)
        let devFail = countFailResults[1]
        #expect(devFail.features.isEmpty)
        #expect(devFail.featureTableError != nil)
        #expect(devFail.summary?.featureTableError != nil)
    }

    // 10. 过滤 Apple 内建设备与物理设备分组
    @Test("Filter Apple/virtual devices and group interfaces by physical device")
    func testFilterAndGroupDevices() {
        let apple = HIDInterfaceInfo(
            vendorID: 0x05AC,
            productID: 0x027C,
            manufacturer: "Apple",
            product: "Apple Internal Keyboard",
            transport: "FIFO",
            locationID: 0x01,
            primaryUsagePage: 0x0001,
            primaryUsage: 0x0006,
            deviceUsagePairs: [],
            maxInputReportSize: 8,
            maxOutputReportSize: 0,
            maxFeatureReportSize: 0,
            serialNumber: nil
        )
        let virtualZero = HIDInterfaceInfo(
            vendorID: 0x0000,
            productID: 0x0000,
            manufacturer: nil,
            product: "Virtual",
            transport: nil,
            locationID: nil,
            primaryUsagePage: 0x0001,
            primaryUsage: 0x0002,
            deviceUsagePairs: [],
            maxInputReportSize: nil,
            maxOutputReportSize: nil,
            maxFeatureReportSize: nil,
            serialNumber: nil
        )
        let logiMouseIf = HIDInterfaceInfo(
            vendorID: 0x046D,
            productID: 0xC54D,
            manufacturer: "Logitech",
            product: "USB Receiver",
            transport: "USB",
            locationID: 0x00130000,
            primaryUsagePage: 0x0001,
            primaryUsage: 0x0002,
            deviceUsagePairs: [HIDUsagePair(usagePage: 0x0001, usage: 0x0002)],
            maxInputReportSize: 13,
            maxOutputReportSize: 0,
            maxFeatureReportSize: 0,
            serialNumber: "347539823234"
        )
        let logiVendorIf = HIDInterfaceInfo(
            vendorID: 0x046D,
            productID: 0xC54D,
            manufacturer: "Logitech",
            product: "USB Receiver",
            transport: "USB",
            locationID: 0x00130000,
            primaryUsagePage: 0xFF00,
            primaryUsage: 0x0001,
            deviceUsagePairs: [HIDUsagePair(usagePage: 0xFF00, usage: 0x0001)],
            maxInputReportSize: 20,
            maxOutputReportSize: 20,
            maxFeatureReportSize: 1,
            serialNumber: "347539823234"
        )

        let all = [apple, virtualZero, logiMouseIf, logiVendorIf]
        let filtered = HIDDeviceEnumerator.filterInterfaces(all, includeAll: false)
        #expect(filtered.count == 2)
        #expect(HIDDeviceEnumerator.filterInterfaces(all, includeAll: true).count == 4)

        let groups = HIDDeviceEnumerator.groupByPhysicalDevice(filtered)
        #expect(groups.count == 1)
        #expect(groups[0].vendorID == 0x046D)
        #expect(groups[0].productID == 0xC54D)
        #expect(groups[0].interfaces.count == 2)
    }

    // 11. 真机抓包样例：Lightspeed 接收器 (0xFF) 和未配对槽位 (0x02) 返回的 HID++ 1.0 错误
    @Test("Real receiver HID++ 1.0 error packet samples decode properly")
    func testRealReceiverErrorSamples() {
        // 真机样例：0x046D:0xC54D devIdx=0xFF 收到 TX: 10 FF 00 1A 00 00 AA 后返回
        let rxReceiver: [UInt8] = [0x10, 0xFF, 0x8F, 0x00, 0x1A, 0x01, 0x00]
        #expect(HIDPPCodec.matchResponse(
            rxReceiver,
            expectedDevIdx: 0xFF,
            expectedFeatIdx: 0x00,
            expectedFunction: 1,
            expectedSWID: 0x0A
        ) == .hidpp10Error(code: 0x01, name: "ERR_INVALID_SUBID"))

        // 真机样例：0x046D:0xC54D devIdx=0x02 收到 TX: 10 02 00 1A 00 00 AA 后返回
        let rxUnpaired: [UInt8] = [0x10, 0x02, 0x8F, 0x00, 0x1A, 0x08, 0x00]
        #expect(HIDPPCodec.matchResponse(
            rxUnpaired,
            expectedDevIdx: 0x02,
            expectedFeatIdx: 0x00,
            expectedFunction: 1,
            expectedSWID: 0x0A
        ) == .hidpp10Error(code: 0x08, name: "ERR_UNKNOWN_DEVICE"))
    }
}
