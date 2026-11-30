import Foundation
import MinaMouseCLI
import Testing
@testable import MinaMouseCore

private final class ScriptedTransport: HIDPPReportTransport {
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
        for packet in responder(requestBytes) {
            if let matched = matcher(packet) {
                verboseLog?("RX (matched): \(HexFormat.spacedHex(packet))")
                return matched
            }
            verboseLog?("RX (ignored): \(HexFormat.spacedHex(packet))")
        }
        throw HIDPPError.timeout
    }
}

private func interfaceInfo(serial: String, usage: UInt32, location: UInt32) -> HIDInterfaceInfo {
    HIDInterfaceInfo(
        vendorID: 0x046D,
        productID: 0xC54D,
        manufacturer: "Logitech",
        product: "USB Receiver",
        transport: "USB",
        locationID: location,
        primaryUsagePage: 0xFF00,
        primaryUsage: usage,
        deviceUsagePairs: [HIDUsagePair(usagePage: 0xFF00, usage: usage)],
        maxInputReportSize: 20,
        maxOutputReportSize: 20,
        maxFeatureReportSize: 1,
        serialNumber: serial
    )
}

private func longSuccess(devIdx: UInt8, featIdx: UInt8, function: UInt8, swid: UInt8, payload: [UInt8]) -> [UInt8] {
    var packet = [UInt8](repeating: 0, count: 20)
    packet[0] = 0x11
    packet[1] = devIdx
    packet[2] = featIdx
    packet[3] = ((function & 0x0F) << 4) | (swid & 0x0F)
    for (offset, byte) in payload.prefix(16).enumerated() {
        packet[4 + offset] = byte
    }
    return packet
}

private func shortSuccess(devIdx: UInt8, featIdx: UInt8, function: UInt8, swid: UInt8, p0: UInt8, p1: UInt8, p2: UInt8) -> [UInt8] {
    [0x10, devIdx, featIdx, ((function & 0x0F) << 4) | (swid & 0x0F), p0, p1, p2]
}

/// 真机样例：GPW3 `0x2202` fn2 direction 0，4 页长报文的参数区（含 3 字节回显）。
/// 第 0 页末尾的 `0x03` 和第 1 页开头的 `0xE8` 拼成 `0x03E8`；`0x0000` 跨第 2/3 页。
private let gpw3DPIRangePages: [[UInt8]] = [
    [0x00, 0x00, 0x00, 0x00, 0x64, 0xE0, 0x01, 0x00, 0xC8, 0xE0, 0x02, 0x01, 0xF4, 0xE0, 0x05, 0x03],
    [0x00, 0x00, 0x01, 0xE8, 0xE0, 0x0A, 0x07, 0xD0, 0xE0, 0x14, 0x13, 0x88, 0xE0, 0x32, 0x27, 0x10],
    [0x00, 0x00, 0x02, 0xE0, 0x64, 0x4E, 0x20, 0xE0, 0x7D, 0x7D, 0x00, 0xE0, 0xC8, 0xAB, 0xE0, 0x00],
    [0x00, 0x00, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00],
]

private let gpw3DPISegments: [DPIRangeSegment] = [
    DPIRangeSegment(start: 100, end: 200, step: 1),
    DPIRangeSegment(start: 200, end: 500, step: 2),
    DPIRangeSegment(start: 500, end: 1000, step: 5),
    DPIRangeSegment(start: 1000, end: 2000, step: 10),
    DPIRangeSegment(start: 2000, end: 5000, step: 20),
    DPIRangeSegment(start: 5000, end: 10000, step: 50),
    DPIRangeSegment(start: 10000, end: 20000, step: 100),
    DPIRangeSegment(start: 20000, end: 32000, step: 125),
    DPIRangeSegment(start: 32000, end: 44000, step: 200),
]

@Suite("M2 battery, DPI, and command tests")
struct M2Tests {
    // 1. 长报文编码，以及长报文同样做 featIdx 静态校验和绑定校验
    @Test("Long request encoding is a 20-byte 0x11 report and obeys featIdx rules")
    func testLongRequestEncodingAndBinding() throws {
        let request = HIDPPRequest(
            devIdx: 0x01,
            featIdx: 0x09,
            featureID: 0x2202,
            function: 6,
            swid: 0x0A,
            parameters: [0x00, 0x03, 0x20, 0x03, 0x20, 0x01]
        )
        let bytes = try HIDPPCodec.encodeLongRequest(request)
        #expect(bytes == [
            0x11, 0x01, 0x09, 0x6A,
            0x00, 0x03, 0x20, 0x03, 0x20, 0x01,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        ])

        let transport = ScriptedTransport { _ in [] }
        #expect(transport.sentPackets.count == 0)

        #expect(throws: HIDPPError.self) {
            _ = try HIDPPCodec.encodeLongRequest(
                HIDPPRequest(
                    devIdx: 0x01,
                    featIdx: 0x00,
                    featureID: 0x2202,
                    function: 6,
                    parameters: [0, 0, 0, 0, 0, 0]
                )
            )
        }
        #expect(throws: HIDPPError.disallowedCommand(featureID: 0x8100, function: 1)) {
            _ = try HIDPPCodec.encodeLongRequest(
                HIDPPRequest(
                    devIdx: 0x01,
                    featIdx: 0x0D,
                    featureID: 0x8100,
                    function: 1,
                    parameters: [0x02, 0, 0, 0]
                )
            )
        }

        let client = HIDPPClient(transport: transport)
        #expect(throws: HIDPPError.self) {
            _ = try client.sendRequest(request, writePermit: .dpiSet)
        }
        #expect(transport.sentPackets.isEmpty)
    }

    @Test("A resolved long write is rejected when featIdx does not match the binding")
    func testLongRequestFeatureBinding() throws {
        let transport = ScriptedTransport { request in
            let dev = request[1]
            let feat = request[2]
            let fn = request[3] >> 4
            let swid = request[3] & 0x0F
            if feat == 0 && fn == 0 {
                return [shortSuccess(devIdx: dev, featIdx: 0, function: 0, swid: swid, p0: 0x09, p1: 0, p2: 0)]
            }
            return []
        }
        let client = HIDPPClient(transport: transport)
        _ = try client.sendRequest(
            HIDPPRequest(devIdx: 0x01, featIdx: 0, featureID: 0, function: 0, params: (0x22, 0x02, 0))
        )
        let before = transport.sentPackets.count
        #expect(throws: HIDPPError.self) {
            _ = try client.sendRequest(
                HIDPPRequest(
                    devIdx: 0x01,
                    featIdx: 0x08,
                    featureID: 0x2202,
                    function: 6,
                    parameters: [0, 0x03, 0x20, 0x03, 0x20, 0]
                ),
                writePermit: .dpiSet
            )
        }
        #expect(transport.sentPackets.count == before)
    }

    // 2. 0x1004 getStatus。构造样例，覆盖充电状态和没有百分比时退回档位。
    @Test("Unified battery status decodes charging states and falls back to the level bitmap")
    func testBatteryStatusDecoding() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let samples: [(UInt8, UInt8, UInt8, UInt8, BatteryLevel, ChargingStatus, Bool)] = [
            (80, 0x04, 0, 0, .good, .discharging, false),
            (80, 0x04, 1, 1, .good, .charging, true),
            (100, 0x08, 2, 1, .full, .almostFull, true),
            (100, 0x08, 3, 1, .full, .full, true),
            (20, 0x02, 4, 1, .low, .slowCharging, true),
            (5, 0x01, 5, 0, .critical, .batteryError, false),
            (0, 0x00, 6, 0, .unknown, .overheating, false),
        ]
        for (discharge, levelBits, status, external, level, charging, externalPower) in samples {
            let state = try HIDPPCodec.decodeUnifiedBatteryStatus(
                payload: [discharge, levelBits, status, external],
                readAt: now
            )
            #expect(state.percentage == (discharge == 0 ? nil : Int(discharge)))
            #expect(state.percentageRaw == discharge)
            #expect(state.level == level)
            #expect(state.levelBits == Int(levelBits))
            #expect(state.charging == charging)
            #expect(state.externalPower == externalPower)
            #expect(state.externalPowerRaw == external)
            #expect(state.readAt == now)
        }

        let overPercent = try HIDPPCodec.decodeUnifiedBatteryStatus(
            payload: [0xFF, 0x04, 0x01, 0x01],
            readAt: now
        )
        #expect(overPercent.percentage == nil)
        #expect(overPercent.percentageRaw == 0xFF)
        #expect(overPercent.level == .good)
        #expect(overPercent.charging == .charging)
        #expect(overPercent.externalPower == true)

        let noPercent = try HIDPPCodec.decodeUnifiedBatteryStatus(
            payload: [0x00, 0x01, 0x00, 0x00],
            readAt: now
        )
        #expect(noPercent.percentage == nil)
        #expect(noPercent.percentageRaw == 0)
        #expect(noPercent.level == .critical)
        #expect(noPercent.charging == .discharging)
        #expect(noPercent.externalPower == false)

        let fullLevel = try HIDPPCodec.decodeUnifiedBatteryStatus(
            payload: [0x00, 0x08, 0x03, 0x01],
            readAt: now
        )
        #expect(fullLevel.percentage == nil)
        #expect(fullLevel.percentageRaw == 0)
        #expect(fullLevel.level == .full)
        #expect(fullLevel.charging == .full)
        #expect(fullLevel.externalPower == true)

        let criticalOverGood = HIDPPCodec.batteryLevel(fromBits: 0x05)
        #expect(criticalOverGood == .critical)
    }

    @Test("Battery notifications with swid 0 are ignored and the real status is returned")
    func testBatteryNotificationIsIgnored() throws {
        let transport = ScriptedTransport { request in
            let dev = request[1]
            let feat = request[2]
            let fn = request[3] >> 4
            let swid = request[3] & 0x0F
            if feat == 0 && fn == 0 {
                return [shortSuccess(devIdx: dev, featIdx: 0, function: 0, swid: swid, p0: 0x06, p1: 0, p2: 5)]
            }
            if feat == 0x06 && fn == 1 {
                let notification = longSuccess(
                    devIdx: dev, featIdx: 0x06, function: 1, swid: 0,
                    payload: [0x10, 0x02, 0x01, 0x00]
                )
                let status = longSuccess(
                    devIdx: dev, featIdx: 0x06, function: 1, swid: swid,
                    payload: [72, 0x04, 0x00, 0x00]
                )
                return [notification, status]
            }
            return []
        }
        let info = interfaceInfo(serial: "347539823234", usage: 1, location: 0x00130000)
        let client = HIDPPClient(transport: transport)
        let device = MouseDevice(
            id: MouseDeviceID.logitech(info: info, devIdx: 0x01),
            vendor: .logitech,
            modelName: "PRO X 2",
            connection: .receiver,
            online: true
        )
        let driver = LogitechMouseDriver(client: client, devIdx: 0x01, device: device)
        let battery = try driver.readBattery(at: Date(timeIntervalSince1970: 1_700_000_000))
        #expect(battery.percentage == 72)
        #expect(battery.level == .good)
        #expect(battery.charging == .discharging)
        #expect(device.id == "logi:sn:347539823234:ff00:0001:01")
    }

    // 3. DPI 范围。真机 4 页走分页、拼接、解析；构造样例覆盖链式边界。
    @Test("Captured GPW3 DPI pages assemble into nine chained ranges")
    func testCapturedDPIList() throws {
        let concatenated = HIDPPCodec.dpiListBytes(fromPagePayloads: gpw3DPIRangePages)
        let decoded = try HIDPPCodec.decodeDPIList(concatenated)
        #expect(decoded == gpw3DPISegments)
        #expect(HIDPPCodec.classifyDPI(value: 800, segments: decoded) == .fits)
        #expect(HIDPPCodec.classifyDPI(value: 1600, segments: decoded) == .fits)
        #expect(HIDPPCodec.classifyDPI(value: 1234, segments: decoded) == .misaligned(step: 10, start: 1000))
        #expect(HIDPPCodec.classifyDPI(value: 50000, segments: decoded) == .outOfRange)

        let transport = ScriptedTransport { request in
            let dev = request[1]
            let feat = request[2]
            let fn = request[3] >> 4
            let swid = request[3] & 0x0F
            if feat == 0 && fn == 0 {
                return [shortSuccess(devIdx: dev, featIdx: 0, function: 0, swid: swid, p0: 0x09, p1: 0, p2: 0)]
            }
            if feat == 0x09 && fn == 2 {
                let page = Int(request[6])
                guard gpw3DPIRangePages.indices.contains(page) else { return [] }
                return [longSuccess(
                    devIdx: dev, featIdx: feat, function: fn, swid: swid,
                    payload: gpw3DPIRangePages[page]
                )]
            }
            return []
        }
        let client = HIDPPClient(transport: transport)
        try resolveDPI(client)
        for page in UInt8(0)..<3 {
            _ = try client.sendRequest(dpiRangeRequest(page: page))
            #expect(client.storedDPISegments(devIdx: 0x01, sensor: 0, direction: 0) == nil)
        }
        _ = try client.sendRequest(dpiRangeRequest(page: 3))
        #expect(client.storedDPISegments(devIdx: 0x01, sensor: 0, direction: 0) == gpw3DPISegments)
    }

    @Test("DPI list parsing keeps discrete points, gaps, and a uint16 split across pages")
    func testDPIListShapes() throws {
        let discrete = try HIDPPCodec.decodeDPIList([0x01, 0x90, 0x03, 0x20, 0x06, 0x40, 0x00, 0x00])
        #expect(discrete == [
            DPIRangeSegment(start: 400, end: 400, step: 0),
            DPIRangeSegment(start: 800, end: 800, step: 0),
            DPIRangeSegment(start: 1600, end: 1600, step: 0),
        ])

        // 离散 400，区间 800–1600/50，离散 2000。端点 800 和 1600 不再各生成一段。
        let mixed = try HIDPPCodec.decodeDPIList([
            0x01, 0x90, 0x03, 0x20, 0xE0, 0x32, 0x06, 0x40, 0x07, 0xD0, 0x00, 0x00,
        ])
        #expect(mixed == [
            DPIRangeSegment(start: 400, end: 400, step: 0),
            DPIRangeSegment(start: 800, end: 1600, step: 50),
            DPIRangeSegment(start: 2000, end: 2000, step: 0),
        ])

        // 合法的不衔接多段：100–200/1，然后 400–800/2。
        let gapped = try HIDPPCodec.decodeDPIList([
            0x00, 0x64, 0xE0, 0x01, 0x00, 0xC8, 0x01, 0x90, 0xE0, 0x02, 0x03, 0x20, 0x00, 0x00,
        ])
        #expect(gapped == [
            DPIRangeSegment(start: 100, end: 200, step: 1),
            DPIRangeSegment(start: 400, end: 800, step: 2),
        ])

        // 构造样例：0x03E8 被拆到两页。
        let split = HIDPPCodec.dpiListBytes(fromPagePayloads: [
            [0x00, 0x00, 0x00, 0x00, 0x64, 0xE0, 0x01, 0x03],
            [0x00, 0x00, 0x01, 0xE8, 0xE0, 0x0A, 0x07, 0xD0, 0x00, 0x00],
        ])
        #expect(try HIDPPCodec.decodeDPIList(split) == [
            DPIRangeSegment(start: 100, end: 1000, step: 1),
            DPIRangeSegment(start: 1000, end: 2000, step: 10),
        ])

        let reading = try HIDPPCodec.decodeSensorDPI(
            payload: [0x00, 0x06, 0x40, 0x03, 0x20, 0x00, 0x00, 0x06, 0x40, 0x02]
        )
        #expect(reading.sensor == 0)
        #expect(reading.effectiveX == 1600)
        #expect(reading.defaultX == 800)
        #expect(reading.rawY == 0)
        #expect(reading.effectiveY == 1600)
        #expect(reading.lod == 2)
    }

    @Test("DPI list parsing rejects a broken chain")
    func testDPIListRejections() {
        let rejected: [[UInt8]] = [
            [0xE0, 0x01, 0x00, 0xC8],
            [0x00, 0x64, 0xE0, 0x00, 0x00, 0xC8],
            [0x00, 0x64, 0xE0, 0x01, 0xE0, 0x02],
            [0x00, 0x64, 0xE0, 0x01],
            [0x00, 0x64, 0xE0, 0x01, 0x00],
            [0x00, 0xC8, 0xE0, 0x01, 0x00, 0x64],
            [0x00, 0x64, 0xE0, 0x01, 0x00, 0x64],
            // 旧构造样例：400–3200/50 然后 2000–4000/100，第二段倒退并重叠。
            [
                0x01, 0x90, 0xE0, 0x32, 0x0C, 0x80, 0x07, 0xD0, 0xE0, 0x64, 0x0F, 0xA0, 0x00, 0x00,
            ],
        ]
        for bytes in rejected {
            #expect(throws: HIDPPError.self) {
                _ = try HIDPPCodec.decodeDPIList(bytes)
            }
        }
    }

    @Test("Captured fn5, battery, onboard mode, and sensor capability bytes decode")
    func testCapturedStatusBytes() throws {
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let reading = try HIDPPCodec.decodeSensorDPI(
            payload: [0x00, 0x03, 0x20, 0x03, 0x20, 0x03, 0x20, 0x03, 0x20, 0x02]
        )
        #expect(reading.effectiveX == 800)
        #expect(reading.effectiveY == 800)
        #expect(reading.defaultX == 800)
        #expect(reading.defaultY == 800)
        #expect(reading.lod == 2)

        let battery = try HIDPPCodec.decodeUnifiedBatteryStatus(
            payload: [0x36, 0x04, 0x01, 0x01],
            readAt: now
        )
        #expect(battery.percentage == 54)
        #expect(battery.percentageRaw == 0x36)
        #expect(battery.level == .good)
        #expect(battery.charging == .charging)
        #expect(battery.externalPower == true)

        let mode = try HIDPPCodec.decodeOnboardMode(payload: [0x01])
        #expect(mode.raw == 0x01)
        #expect(mode.mode == .onboard)

        let caps = try HIDPPCodec.decodeSensorCapabilities(payload: [0x00, 0x05, 0x0F])
        #expect(caps.supportsYAxis == true)
        #expect(caps.supportsLOD == true)
        #expect(caps.flags == 0x0F)
    }

    @Test("DPI range paging uses an aligned terminator and checks the echoed header")
    func testDPIRangePageFraming() throws {
        // 13 字节页。末尾两个 0x00 跨在 uint16 边界上：0x0700 的低字节，加上下一个值的高字节。
        let oddBoundary: [UInt8] = [
            0x00, 0x64, 0x00, 0xC8, 0x01, 0x2C, 0x01, 0x90, 0xE0, 0x0A, 0x07, 0x00, 0x00,
        ]
        #expect(HIDPPCodec.dpiListHasAlignedTerminator(oddBoundary) == false)
        #expect(oddBoundary.suffix(2) == [0x00, 0x00])

        let held = ScriptedTransport { request in
            framedRangeResponse(request, pagePayloads: [
                0: [0x00, 0x00, 0x00] + oddBoundary,
                1: [0x00, 0x00, 0x01, 0x00, 0x11, 0x22],
            ])
        }
        let client = HIDPPClient(transport: held)
        try resolveDPI(client)
        _ = try client.sendRequest(dpiRangeRequest(page: 0))
        #expect(client.storedDPISegments(devIdx: 0x01, sensor: 0, direction: 0) == nil)
        _ = try client.sendRequest(dpiRangeRequest(page: 1))
        #expect(client.storedDPISegments(devIdx: 0x01, sensor: 0, direction: 0) == [
            DPIRangeSegment(start: 100, end: 100, step: 0),
            DPIRangeSegment(start: 200, end: 200, step: 0),
            DPIRangeSegment(start: 300, end: 300, step: 0),
            DPIRangeSegment(start: 400, end: 1792, step: 10),
        ])

        let earlyEnd = ScriptedTransport { request in
            framedRangeResponse(request, pagePayloads: [
                0: [0x00, 0x00, 0x00, 0x00, 0x64, 0x00, 0x00, 0xFF, 0xFF, 0x11],
            ])
        }
        let earlyClient = HIDPPClient(transport: earlyEnd)
        try resolveDPI(earlyClient)
        _ = try earlyClient.sendRequest(dpiRangeRequest(page: 0))
        #expect(earlyClient.storedDPISegments(devIdx: 0x01, sensor: 0, direction: 0) == [
            DPIRangeSegment(start: 100, end: 100, step: 0),
        ])

        let skipped = ScriptedTransport { request in
            framedRangeResponse(request, pagePayloads: [
                0: [0x00, 0x00, 0x00] + [UInt8](repeating: 0x11, count: 13),
                2: [0x00, 0x00, 0x02, 0x00, 0x00],
            ])
        }
        let skippedClient = HIDPPClient(transport: skipped)
        try resolveDPI(skippedClient)
        _ = try skippedClient.sendRequest(dpiRangeRequest(page: 0))
        #expect(throws: HIDPPError.self) {
            _ = try skippedClient.sendRequest(dpiRangeRequest(page: 2))
        }

        let fresh = HIDPPClient(transport: ScriptedTransport { request in
            framedRangeResponse(request, pagePayloads: [
                1: [0x00, 0x00, 0x01, 0x00, 0x64, 0x00, 0x00],
            ])
        })
        try resolveDPI(fresh)
        #expect(throws: HIDPPError.self) {
            _ = try fresh.sendRequest(dpiRangeRequest(page: 1))
        }

        let badEcho = HIDPPClient(transport: ScriptedTransport { request in
            let dev = request[1]
            let feat = request[2]
            let fn = request[3] >> 4
            let swid = request[3] & 0x0F
            if feat == 0 && fn == 0 {
                return [shortSuccess(devIdx: dev, featIdx: 0, function: 0, swid: swid, p0: 0x09, p1: 0, p2: 0)]
            }
            if feat == 0x09 && fn == 2 {
                return [longSuccess(
                    devIdx: dev, featIdx: feat, function: fn, swid: swid,
                    payload: [0x01, request[5], 0x05, 0x00, 0x64, 0x00, 0x00]
                )]
            }
            return []
        })
        try resolveDPI(badEcho)
        #expect(throws: HIDPPError.self) {
            _ = try badEcho.sendRequest(dpiRangeRequest(page: 0))
        }
        #expect(badEcho.storedDPISegments(devIdx: 0x01, sensor: 0, direction: 0) == nil)
    }

    // 4. 写入门控
    @Test("DPI write gate rejects a missing permit, a bad value, and a missing read, then allows a valid write")
    func testDPIWriteGate() throws {
        let transport = ScriptedTransport { request in
            dpiGateResponses(request)
        }
        let client = HIDPPClient(transport: transport)
        try resolveDPI(client)

        let write = dpiWrite(featIdx: 0x09, dpi: 800)
        #expect(throws: HIDPPError.writeNotPermitted(featureID: 0x2202, function: 6)) {
            _ = try client.sendRequest(write)
        }
        #expect(transport.sentPackets.count == 1)

        try loadRanges(client, direction: 0)
        let beforeRead = transport.sentPackets.count
        #expect(throws: HIDPPError.dpiCurrentNotRead(devIdx: 0x01, sensor: 0)) {
            _ = try client.sendRequest(write, writePermit: .dpiSet)
        }
        #expect(transport.sentPackets.count == beforeRead)

        try readCurrentDPI(client)
        let outOfRange = dpiWrite(featIdx: 0x09, dpi: 100)
        let beforeRange = transport.sentPackets.count
        #expect(throws: HIDPPError.dpiOutOfRange(value: 100, direction: 0)) {
            _ = try client.sendRequest(outOfRange, writePermit: .dpiSet)
        }
        #expect(transport.sentPackets.count == beforeRange)

        let misaligned = dpiWrite(featIdx: 0x09, dpi: 420)
        #expect(throws: HIDPPError.dpiStepMisaligned(value: 420, step: 50, rangeStart: 400, direction: 0)) {
            _ = try client.sendRequest(misaligned, writePermit: .dpiSet)
        }
        let sentBeforeWrite = transport.sentPackets.count
        let payload = try client.sendRequest(write, writePermit: .dpiSet)
        #expect(payload.count == 16)
        #expect(transport.sentPackets.count == sentBeforeWrite + 1)
        #expect(transport.sentPackets.last == [
            0x11, 0x01, 0x09, 0x6A,
            0x00, 0x03, 0x20, 0x00, 0x00, 0x00,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        ])

        _ = try client.sendRequest(
            HIDPPRequest(devIdx: 0x01, featIdx: 0, featureID: 0, function: 1, params: (0, 0, 0xAA))
        )
        _ = try client.sendRequest(
            HIDPPRequest(devIdx: 0x01, featIdx: 0, featureID: 0, function: 0, params: (0x22, 0x02, 0))
        )
        #expect(throws: HIDPPError.dpiCurrentNotRead(devIdx: 0x01, sensor: 0)) {
            _ = try client.sendRequest(write, writePermit: .dpiSet)
        }

        #expect(throws: HIDPPError.disallowedCommand(featureID: 0x8061, function: 0)) {
            _ = try client.sendRequest(
                HIDPPRequest(devIdx: 0x01, featIdx: 0x0C, featureID: 0x8061, function: 0)
            )
        }
    }

    @Test("DPI write gate rejects a missing range, a bad Y value, a short fn5, and a permit on a read")
    func testDPIWriteGateGaps() throws {
        let rangeTransport = ScriptedTransport { dpiGateResponses($0) }
        let missingRange = HIDPPClient(transport: rangeTransport)
        try resolveDPI(missingRange)
        try readCurrentDPI(missingRange)
        let beforeRange = rangeTransport.sentPackets.count
        #expect(throws: HIDPPError.dpiRangeNotLoaded(devIdx: 0x01, sensor: 0, direction: 0)) {
            _ = try missingRange.sendRequest(dpiWrite(featIdx: 0x09, dpi: 800), writePermit: .dpiSet)
        }
        #expect(rangeTransport.sentPackets.count == beforeRange)

        let missingY = HIDPPClient(transport: ScriptedTransport { dpiGateResponses($0) })
        try resolveDPI(missingY)
        try loadRanges(missingY, direction: 0)
        try readCurrentDPI(missingY)
        #expect(throws: HIDPPError.dpiRangeNotLoaded(devIdx: 0x01, sensor: 0, direction: 1)) {
            _ = try missingY.sendRequest(dpiWrite(featIdx: 0x09, dpi: 800, y: 800), writePermit: .dpiSet)
        }
        try loadRanges(missingY, direction: 1)
        #expect(throws: HIDPPError.dpiOutOfRange(value: 100, direction: 1)) {
            _ = try missingY.sendRequest(dpiWrite(featIdx: 0x09, dpi: 800, y: 100), writePermit: .dpiSet)
        }

        let shortRead = HIDPPClient(transport: ScriptedTransport { request in
            let fn = request[3] >> 4
            if request[2] == 0x09 && fn == 5 {
                return [shortSuccess(
                    devIdx: request[1], featIdx: 0x09, function: 5, swid: request[3] & 0x0F,
                    p0: 0x00, p1: 0x03, p2: 0x20
                )]
            }
            return dpiGateResponses(request)
        })
        try resolveDPI(shortRead)
        try loadRanges(shortRead, direction: 0)
        try readCurrentDPI(shortRead)
        #expect(throws: HIDPPError.dpiCurrentNotRead(devIdx: 0x01, sensor: 0)) {
            _ = try shortRead.sendRequest(dpiWrite(featIdx: 0x09, dpi: 800), writePermit: .dpiSet)
        }

        let wrongSensor = HIDPPClient(transport: ScriptedTransport { request in
            let fn = request[3] >> 4
            if request[2] == 0x09 && fn == 5 {
                return [longSuccess(
                    devIdx: request[1], featIdx: 0x09, function: 5, swid: request[3] & 0x0F,
                    payload: [0x01, 0x03, 0x20, 0x03, 0x20, 0x03, 0x20, 0x03, 0x20, 0x02]
                )]
            }
            return dpiGateResponses(request)
        })
        try resolveDPI(wrongSensor)
        try loadRanges(wrongSensor, direction: 0)
        try readCurrentDPI(wrongSensor)
        #expect(throws: HIDPPError.dpiCurrentNotRead(devIdx: 0x01, sensor: 0)) {
            _ = try wrongSensor.sendRequest(dpiWrite(featIdx: 0x09, dpi: 800), writePermit: .dpiSet)
        }

        let readTransport = ScriptedTransport { dpiGateResponses($0) }
        let permittedRead = HIDPPClient(transport: readTransport)
        try resolveDPI(permittedRead)
        let beforeRead = readTransport.sentPackets.count
        #expect(throws: HIDPPError.writeNotPermitted(featureID: 0x2202, function: 5)) {
            _ = try permittedRead.sendRequest(
                HIDPPRequest(devIdx: 0x01, featIdx: 0x09, featureID: 0x2202, function: 5, params: (0, 0, 0)),
                writePermit: .dpiSet
            )
        }
        #expect(readTransport.sentPackets.count == beforeRead)

        let armedTransport = ScriptedTransport { dpiGateResponses($0) }
        let armed = HIDPPClient(transport: armedTransport)
        try resolveDPI(armed)
        try loadRanges(armed, direction: 0)
        try readCurrentDPI(armed)
        let beforeLength = armedTransport.sentPackets.count
        #expect(throws: HIDPPError.malformedPacket("setSensorDpi requires 6 parameter bytes")) {
            _ = try armed.sendRequest(
                HIDPPRequest(
                    devIdx: 0x01, featIdx: 0x09, featureID: 0x2202, function: 6,
                    parameters: [0x00, 0x03, 0x20, 0x00, 0x00, 0x00, 0xFF]
                ),
                writePermit: .dpiSet
            )
        }
        #expect(throws: HIDPPError.malformedPacket("setSensorDpi requires 6 parameter bytes")) {
            _ = try armed.sendRequest(
                HIDPPRequest(
                    devIdx: 0x01, featIdx: 0x09, featureID: 0x2202, function: 6,
                    parameters: [0x00, 0x03, 0x20, 0x00, 0x00]
                ),
                writePermit: .dpiSet
            )
        }
        #expect(armedTransport.sentPackets.count == beforeLength)
    }

    // 5. dry-run 报文一致，且没有发送
    @Test("dpi set --dry-run matches the expected long report and does not send it")
    func testDryRunDoesNotSend() throws {
        let encoded = try HIDPPCodec.encodeLongRequest(
            HIDPPRequest(
                devIdx: 0x01,
                featIdx: 0x09,
                featureID: 0x2202,
                function: 6,
                swid: 0x0A,
                parameters: [0x00, 0x03, 0x20, 0x03, 0x20, 0x01]
            )
        )
        #expect(encoded == [
            0x11, 0x01, 0x09, 0x6A,
            0x00, 0x03, 0x20, 0x03, 0x20, 0x01,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        ])

        let transport = ScriptedTransport { request in
            fullMouseResponses(request)
        }
        let info = interfaceInfo(serial: "347539823234", usage: 1, location: 0x00130000)
        let client = HIDPPClient(transport: transport)
        let device = MouseDevice(
            id: MouseDeviceID.logitech(info: info, devIdx: 0x01),
            vendor: .logitech,
            modelName: "PRO X 2",
            connection: .receiver,
            online: true
        )
        let driver = LogitechMouseDriver(client: client, devIdx: 0x01, device: device)
        let preview = try driver.previewSetDPI(800)
        #expect(preview.dryRun == true)
        #expect(preview.previousX == 400)
        #expect(preview.requested == 800)
        #expect(preview.readbackX == nil)
        #expect(preview.requestBytes == encoded)
        #expect(transport.sentPackets.allSatisfy { packet in
            packet.count < 4 || packet[2] != 0x09 || (packet[3] >> 4) != 6
        })
        let beforeWrite = transport.sentPackets.count
        let written = try driver.setDPI(800)
        let wrote = Array(transport.sentPackets.dropFirst(beforeWrite))
        #expect(written.readbackX == 400)
        #expect(packetCount(wrote, feat: 0x09, function: 6) == 1)
        #expect(packetCount(wrote, feat: 0x09, function: 2) == 2)
        #expect(packetCount(wrote, feat: 0x09, function: 1) == 1)
        #expect(packetCount(wrote, feat: 0x09, function: 5) == 2)
        #expect(packetCount(wrote, feat: 0x0D, function: 2) == 1)
    }

    // 6. 多接口、多 devIdx。构造样例。
    @Test("Discovery walks every interface and devIdx and keeps stable ids")
    func testMultiInterfaceDiscovery() {
        let first = ScriptedTransport { request in
            identityResponses(request, names: [0x01: "PRO X 2"])
        }
        let second = ScriptedTransport { request in
            if request[1] == 0x02 {
                return []
            }
            return identityResponses(request, names: [0x03: "G502"])
        }
        let report = LogitechDeviceDiscovery.discover(interfaces: [
            (interfaceInfo(serial: "AAA", usage: 1, location: 0x00130000), HIDPPClient(transport: first)),
            (interfaceInfo(serial: "BBB", usage: 2, location: 0x00140000), HIDPPClient(transport: second)),
        ])
        #expect(report.sawTimeout == true)
        #expect(report.devices.map(\.device.modelName) == ["PRO X 2", "G502"])
        #expect(report.devices.map(\.device.id) == [
            "logi:sn:AAA:ff00:0001:01",
            "logi:sn:BBB:ff00:0002:03",
        ])
        #expect(report.devices.map(\.device.connection) == [.receiver, .receiver])
        #expect(report.devices.allSatisfy { $0.device.online })
        #expect(Set(report.devices.map(\.devIdx)) == [0x01, 0x03])
    }

    // 7. 命令行解析
    @Test("CLI parser accepts each subcommand and rejects missing or unknown arguments")
    func testCLIParser() throws {
        #expect(try CLIParser.parse(["minamouse-cli", "devices", "--json", "--verbose"]) == .devices(json: true, verbose: true))
        #expect(try CLIParser.parse(["minamouse-cli", "battery"]) == .battery(deviceID: nil, json: false, verbose: false))
        #expect(try CLIParser.parse(["minamouse-cli", "battery", "--device", "logi:sn:AAA:ff00:0001:01", "--json"])
            == .battery(deviceID: "logi:sn:AAA:ff00:0001:01", json: true, verbose: false))
        #expect(try CLIParser.parse(["minamouse-cli", "dpi", "get", "--verbose"]) == .dpiGet(deviceID: nil, json: false, verbose: true))
        #expect(try CLIParser.parse(["minamouse-cli", "dpi", "set", "800", "--dry-run", "--device=abc", "--json"])
            == .dpiSet(value: 800, deviceID: "abc", dryRun: true, json: true, verbose: false))
        #expect(try CLIParser.parse(["minamouse-cli", "dpi", "set", "--dry-run", "--device", "abc", "1600"])
            == .dpiSet(value: 1600, deviceID: "abc", dryRun: true, json: false, verbose: false))
        #expect(try CLIParser.parse(["minamouse-cli", "list", "--json"]) == .list(includeAll: false, json: true, verbose: false))
        #expect(try CLIParser.parse(["minamouse-cli", "probe-logitech", "--timeout-ms", "50"])
            == .probeLogitech(json: false, timeoutMs: 50, verbose: false))
        #expect(try CLIParser.parse(["minamouse-cli", "--help"]) == .help)

        #expect(throws: CLIParseError.missingSubcommand) {
            _ = try CLIParser.parse(["minamouse-cli"])
        }
        #expect(throws: CLIParseError.unknownSubcommand("nope")) {
            _ = try CLIParser.parse(["minamouse-cli", "nope"])
        }
        #expect(throws: CLIParseError.unknownOption("--bogus")) {
            _ = try CLIParser.parse(["minamouse-cli", "devices", "--bogus"])
        }
        #expect(throws: CLIParseError.missingOptionValue("--device")) {
            _ = try CLIParser.parse(["minamouse-cli", "battery", "--device"])
        }
        #expect(throws: CLIParseError.missingDPIAction) {
            _ = try CLIParser.parse(["minamouse-cli", "dpi"])
        }
        #expect(throws: CLIParseError.unknownSubcommand("dpi foo")) {
            _ = try CLIParser.parse(["minamouse-cli", "dpi", "foo"])
        }
        #expect(throws: CLIParseError.missingDPIValue) {
            _ = try CLIParser.parse(["minamouse-cli", "dpi", "set", "--dry-run"])
        }
        #expect(try CLIParser.parse(["minamouse-cli", "dpi", "set", "0"])
            == .dpiSet(value: 0, deviceID: nil, dryRun: false, json: false, verbose: false))
        #expect(try CLIParser.parse(["minamouse-cli", "dpi", "set", "70000"])
            == .dpiSet(value: 70000, deviceID: nil, dryRun: false, json: false, verbose: false))
        #expect(try CLIParser.parse(["minamouse-cli", "dpi", "set", "-100"])
            == .dpiSet(value: -100, deviceID: nil, dryRun: false, json: false, verbose: false))
        #expect(try CLIParser.parse(["minamouse-cli", "dpi", "index", "get", "--json", "--verbose"])
            == .dpiIndexGet(deviceID: nil, json: true, verbose: true))
        #expect(try CLIParser.parse(["minamouse-cli", "dpi", "index", "set", "2", "--dry-run", "--device=abc", "--json"])
            == .dpiIndexSet(index: 2, deviceID: "abc", dryRun: true, json: true, verbose: false))
        #expect(try CLIParser.parse(["minamouse-cli", "dpi", "index", "set", "--dry-run", "--device", "abc", "0"])
            == .dpiIndexSet(index: 0, deviceID: "abc", dryRun: true, json: false, verbose: false))
        #expect(throws: CLIParseError.missingDPIIndexAction) {
            _ = try CLIParser.parse(["minamouse-cli", "dpi", "index"])
        }
        #expect(throws: CLIParseError.missingDPIIndexValue) {
            _ = try CLIParser.parse(["minamouse-cli", "dpi", "index", "set", "--dry-run"])
        }
        #expect(throws: CLIParseError.unknownSubcommand("dpi index foo")) {
            _ = try CLIParser.parse(["minamouse-cli", "dpi", "index", "foo"])
        }
        #expect(CLIExitCode.code(for: HIDPPError.dpiIndexOutOfRange(index: 5)) == 5)
        #expect(CLIExitCode.code(for: HIDPPError.dpiIndexModeNotRead(devIdx: 0x01)) == 4)
        #expect(CLIExitCode.code(for: HIDPPError.dpiIndexModeNotOnboard(devIdx: 0x01, modeRaw: 0x02)) == 4)
        #expect(CLIExitCode.code(for: HIDPPError.dpiIndexNotRead(devIdx: 0x01)) == 4)
        #expect(CLIExitCode.code(for: HIDPPError.dpiIndexUnchanged(index: 2)) == 0)
        #expect(CLIExitCode.code(for: HIDPPError.dpiIndexReadbackMismatch(requested: 2, actual: 0)) == 7)
        #expect(throws: CLIParseError.invalidOptionValue("dpi", "fast")) {
            _ = try CLIParser.parse(["minamouse-cli", "dpi", "set", "fast"])
        }
        #expect(throws: CLIParseError.missingRequiredOption("--out <dir>")) {
            _ = try CLIParser.parse(["minamouse-cli", "dump-descriptors"])
        }
        #expect(throws: CLIParseError.unexpectedArgument("extra")) {
            _ = try CLIParser.parse(["minamouse-cli", "list", "extra"])
        }
        #expect(CLIExitCode.code(for: CLIParseError.missingSubcommand) == 64)
        #expect(CLIExitCode.code(for: HIDPPError.timeout) == 3)
        #expect(CLIExitCode.code(for: HIDPPError.writeNotPermitted(featureID: 0x2202, function: 6)) == 4)
        #expect(CLIExitCode.code(for: HIDPPError.dpiOutOfRange(value: 1, direction: 0)) == 5)
        #expect(CLIExitCode.code(for: HIDPPError.dpiStepMisaligned(value: 1, step: 50, rangeStart: 400, direction: 0)) == 5)
        #expect(CLIExitCode.code(for: CLICommandError.deviceNotFound("missing")) == 2)

        #expect(throws: CLICommandError.noResponse(
            "No device responded. The mouse may be asleep; move it and retry."
        )) {
            _ = try DeviceSelector.select(
                ids: [],
                requestedID: "logi:sn:AAA:ff00:0001:01",
                sawTimeout: true,
                failureMessage: nil
            )
        }
        #expect(CLIExitCode.code(for: CLICommandError.noResponse("asleep")) == 3)
        #expect(throws: CLICommandError.deviceNotFound("No online device with id missing.")) {
            _ = try DeviceSelector.select(ids: [], requestedID: "missing", sawTimeout: false, failureMessage: nil)
        }
        #expect(try DeviceSelector.select(
            ids: ["logi:sn:AAA:ff00:0001:01"],
            requestedID: "logi:sn:AAA:ff00:0001:01",
            sawTimeout: false,
            failureMessage: nil
        ) == 0)
    }

    @Test("DPI 0 and values above 65535 fail with exit code 5 before a packet is sent")
    func testExtremeDPIExitCode() throws {
        let transport = ScriptedTransport { _ in [] }
        let info = interfaceInfo(serial: "347539823234", usage: 1, location: 0x00130000)
        let driver = LogitechMouseDriver(
            client: HIDPPClient(transport: transport),
            devIdx: 0x01,
            device: MouseDevice(
                id: MouseDeviceID.logitech(info: info, devIdx: 0x01),
                vendor: .logitech,
                modelName: "PRO X 2",
                connection: .receiver,
                online: true
            )
        )
        for value in [0, 70_000, -100] {
            #expect(throws: HIDPPError.dpiOutOfRange(value: value, direction: 0)) {
                _ = try driver.setDPI(value)
            }
            #expect(CLIExitCode.code(for: HIDPPError.dpiOutOfRange(value: value, direction: 0)) == 5)
        }
        #expect(transport.sentPackets.isEmpty)
    }
}

private func dpiRangeRequest(page: UInt8) -> HIDPPRequest {
    HIDPPRequest(
        devIdx: 0x01,
        featIdx: 0x09,
        featureID: 0x2202,
        function: 2,
        params: (0, 0, page)
    )
}

private func framedRangeResponse(_ request: [UInt8], pagePayloads: [UInt8: [UInt8]]) -> [[UInt8]] {
    let dev = request[1]
    let feat = request[2]
    let fn = request[3] >> 4
    let swid = request[3] & 0x0F
    if feat == 0 && fn == 0 {
        return [shortSuccess(devIdx: dev, featIdx: 0, function: 0, swid: swid, p0: 0x09, p1: 0, p2: 0)]
    }
    if feat == 0x09 && fn == 2, let payload = pagePayloads[request[6]] {
        return [longSuccess(devIdx: dev, featIdx: feat, function: fn, swid: swid, payload: payload)]
    }
    return []
}

private func packetCount(_ packets: [[UInt8]], feat: UInt8, function: UInt8) -> Int {
    packets.filter { packet in
        packet.count >= 4 && packet[2] == feat && (packet[3] >> 4) == function
    }.count
}

private func dpiWrite(featIdx: UInt8, dpi: Int, lod: UInt8 = 0, y: Int = 0) -> HIDPPRequest {
    HIDPPRequest(
        devIdx: 0x01,
        featIdx: featIdx,
        featureID: 0x2202,
        function: 6,
        parameters: [
            0x00,
            UInt8((dpi >> 8) & 0xFF), UInt8(dpi & 0xFF),
            UInt8((y >> 8) & 0xFF), UInt8(y & 0xFF),
            lod,
        ]
    )
}

private func resolveDPI(_ client: HIDPPClient) throws {
    _ = try client.sendRequest(
        HIDPPRequest(devIdx: 0x01, featIdx: 0, featureID: 0, function: 0, params: (0x22, 0x02, 0))
    )
}

private func loadRanges(_ client: HIDPPClient, direction: UInt8) throws {
    _ = try client.sendRequest(
        HIDPPRequest(
            devIdx: 0x01,
            featIdx: 0x09,
            featureID: 0x2202,
            function: 2,
            params: (0, direction, 0)
        )
    )
}

private func readCurrentDPI(_ client: HIDPPClient) throws {
    _ = try client.sendRequest(
        HIDPPRequest(devIdx: 0x01, featIdx: 0x09, featureID: 0x2202, function: 5, params: (0, 0, 0))
    )
}

private func dpiGateResponses(_ request: [UInt8]) -> [[UInt8]] {
    let dev = request[1]
    let feat = request[2]
    let fn = request[3] >> 4
    let swid = request[3] & 0x0F
    if feat == 0 && fn == 1 {
        return [shortSuccess(devIdx: dev, featIdx: 0, function: 1, swid: swid, p0: 0x04, p1: 0x02, p2: request[6])]
    }
    if feat == 0 && fn == 0 {
        return [shortSuccess(devIdx: dev, featIdx: 0, function: 0, swid: swid, p0: 0x09, p1: 0, p2: 0)]
    }
    if feat == 0x09 && fn == 2 {
        let payload: [UInt8] = [request[4], request[5], request[6], 0x01, 0x90, 0xE0, 0x32, 0x0C, 0x80, 0x00, 0x00]
        return [longSuccess(devIdx: dev, featIdx: feat, function: fn, swid: swid, payload: payload)]
    }
    if feat == 0x09 && fn == 5 {
        return [longSuccess(
            devIdx: dev, featIdx: feat, function: fn, swid: swid,
            payload: [0x00, 0x01, 0x90, 0x01, 0x90, 0x00, 0x00, 0x00, 0x00, 0x00]
        )]
    }
    if feat == 0x09 && fn == 6 {
        return [longSuccess(devIdx: dev, featIdx: feat, function: fn, swid: swid, payload: Array(request.dropFirst(4)))]
    }
    return []
}

private func fullMouseResponses(_ request: [UInt8]) -> [[UInt8]] {
    let dev = request[1]
    let feat = request[2]
    let fn = request[3] >> 4
    let swid = request[3] & 0x0F
    if feat == 0 && fn == 0 {
        let featureID = (UInt16(request[4]) << 8) | UInt16(request[5])
        let index: UInt8 = featureID == 0x8100 ? 0x0D : 0x09
        return [shortSuccess(devIdx: dev, featIdx: 0, function: 0, swid: swid, p0: index, p1: 0, p2: 0)]
    }
    if feat == 0x09 && fn == 1 {
        return [shortSuccess(devIdx: dev, featIdx: feat, function: fn, swid: swid, p0: 0, p1: 0, p2: 0x03)]
    }
    if feat == 0x09 && fn == 2 {
        let payload: [UInt8] = [request[4], request[5], request[6], 0x01, 0x90, 0xE0, 0x32, 0x0C, 0x80, 0x00, 0x00]
        return [longSuccess(devIdx: dev, featIdx: feat, function: fn, swid: swid, payload: payload)]
    }
    if feat == 0x09 && fn == 5 {
        return [longSuccess(
            devIdx: dev, featIdx: feat, function: fn, swid: swid,
            payload: [0x00, 0x01, 0x90, 0x01, 0x90, 0x01, 0x90, 0x01, 0x90, 0x01]
        )]
    }
    if feat == 0x0D && fn == 2 {
        return [shortSuccess(devIdx: dev, featIdx: feat, function: fn, swid: swid, p0: 0x02, p1: 0, p2: 0)]
    }
    if feat == 0x09 && fn == 6 {
        return [longSuccess(
            devIdx: dev, featIdx: feat, function: fn, swid: swid,
            payload: Array(request.dropFirst(4))
        )]
    }
    return []
}

private func identityResponses(_ request: [UInt8], names: [UInt8: String]) -> [[UInt8]] {
    let dev = request[1]
    let feat = request[2]
    let fn = request[3] >> 4
    let swid = request[3] & 0x0F
    guard let name = names[dev] else {
        return [[0x10, dev, 0x8F, feat, request[3], 0x08, 0x00]]
    }
    if feat == 0 && fn == 1 {
        return [shortSuccess(devIdx: dev, featIdx: 0, function: 1, swid: swid, p0: 0x04, p1: 0x02, p2: request.count > 6 ? request[6] : 0)]
    }
    if feat == 0 && fn == 0 {
        return [shortSuccess(devIdx: dev, featIdx: 0, function: 0, swid: swid, p0: 0x03, p1: 0, p2: 0)]
    }
    if feat == 0x03 && fn == 0 {
        return [shortSuccess(devIdx: dev, featIdx: feat, function: 0, swid: swid, p0: UInt8(name.utf8.count), p1: 0, p2: 0)]
    }
    if feat == 0x03 && fn == 1 {
        var payload = Array(name.utf8)
        if payload.count < 16 {
            payload.append(contentsOf: Array(repeating: 0, count: 16 - payload.count))
        }
        return [longSuccess(devIdx: dev, featIdx: feat, function: 1, swid: swid, payload: payload)]
    }
    return []
}
