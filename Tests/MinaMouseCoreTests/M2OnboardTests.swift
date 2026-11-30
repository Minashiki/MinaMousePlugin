import Foundation
import MinaMouseCLI
import Testing
@testable import MinaMouseCore

private final class OnboardScriptedTransport: HIDPPReportTransport {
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
        for packet in responder(requestBytes) {
            if let matched = matcher(packet) {
                return matched
            }
        }
        throw HIDPPError.timeout
    }
}

private func shortPacket(devIdx: UInt8, featIdx: UInt8, function: UInt8, swid: UInt8, p0: UInt8, p1: UInt8, p2: UInt8) -> [UInt8] {
    [0x10, devIdx, featIdx, ((function & 0x0F) << 4) | (swid & 0x0F), p0, p1, p2]
}

private func longPacket(devIdx: UInt8, featIdx: UInt8, function: UInt8, swid: UInt8, payload: [UInt8]) -> [UInt8] {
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

private func sectorWithCRC(_ prefix: [UInt8], sectorSize: Int) -> [UInt8] {
    var body = Array(prefix.prefix(sectorSize - 2))
    if body.count < sectorSize - 2 {
        body.append(contentsOf: Array(repeating: 0xFF, count: sectorSize - 2 - body.count))
    }
    let crc = HIDPPCodec.crcCCITT(body)
    body.append(UInt8(crc >> 8))
    body.append(UInt8(crc & 0xFF))
    return body
}

private func sampleInfo(sectorSize: Int = 32, profileCount: UInt8 = 2, format: UInt8 = 0x03) -> [UInt8] {
    [
        0x01, format, 0x01, profileCount, 0x01, 0x05, 0x08,
        UInt8((sectorSize >> 8) & 0xFF), UInt8(sectorSize & 0xFF),
        0x0A, 0x02, 0x00, 0x00, 0x00, 0x00, 0x00,
    ]
}

private func sampleSectors() -> [UInt16: [UInt8]] {
    let directory = sectorWithCRC([
        0x00, 0x01, 0x01, 0x00,
        0x00, 0x02, 0x00, 0x00,
    ], sectorSize: 32)
    let current = sectorWithCRC([
        0x02, 0x01, 0x00,
        0x90, 0x01,
        0x20, 0x03,
        0xB0, 0x04,
        0x60, 0x09,
        0x00, 0x00,
    ], sectorSize: 32)
    let other = sectorWithCRC([
        0x02, 0x00, 0x01,
        0x40, 0x06,
        0x80, 0x0C,
        0x00, 0x00,
        0x00, 0x00,
        0x00, 0x00,
    ], sectorSize: 32)
    return [0x0000: directory, 0x0001: current, 0x0002: other]
}

private func onboardReplies(
    _ request: [UInt8],
    sectors: [UInt16: [UInt8]],
    info: [UInt8],
    profileUnknown: UInt8 = 0,
    profileIndex: UInt8 = 0,
    dpiIndex: UInt8 = 1
) -> [[UInt8]] {
    let dev = request[1]
    let feat = request[2]
    let function = request[3] >> 4
    let swid = request[3] & 0x0F
    if feat == 0 && function == 0 {
        let featureID = (UInt16(request[4]) << 8) | UInt16(request[5])
        let index: UInt8 = featureID == 0x8100 ? 0x0D : 0x00
        return [shortPacket(devIdx: dev, featIdx: 0, function: 0, swid: swid, p0: index, p1: 0, p2: 0)]
    }
    guard feat == 0x0D else { return [] }
    switch function {
    case 0:
        return [longPacket(devIdx: dev, featIdx: feat, function: function, swid: swid, payload: info)]
    case 2:
        return [shortPacket(devIdx: dev, featIdx: feat, function: function, swid: swid, p0: 0x01, p1: 0, p2: 0)]
    case 4:
        return [shortPacket(devIdx: dev, featIdx: feat, function: function, swid: swid, p0: profileUnknown, p1: profileIndex, p2: 0)]
    case 11:
        return [shortPacket(devIdx: dev, featIdx: feat, function: function, swid: swid, p0: dpiIndex, p1: 0, p2: 0)]
    case 5:
        guard request.count >= 8 else { return [] }
        let sector = (UInt16(request[4]) << 8) | UInt16(request[5])
        let offset = (Int(request[6]) << 8) | Int(request[7])
        guard let data = sectors[sector], offset >= 0, offset < data.count else { return [] }
        var chunk = Array(data[offset..<min(offset + 16, data.count)])
        if chunk.count < 16 {
            chunk.append(contentsOf: Array(repeating: 0, count: 16 - chunk.count))
        }
        return [longPacket(devIdx: dev, featIdx: feat, function: function, swid: swid, payload: chunk)]
    default:
        return []
    }
}

private func makeDriver(_ transport: OnboardScriptedTransport) -> LogitechMouseDriver {
    let info = HIDInterfaceInfo(
        vendorID: 0x046D,
        productID: 0xC54D,
        manufacturer: "Logitech",
        product: "USB Receiver",
        transport: "USB",
        locationID: 0x00130000,
        primaryUsagePage: 0xFF00,
        primaryUsage: 1,
        deviceUsagePairs: [HIDUsagePair(usagePage: 0xFF00, usage: 1)],
        maxInputReportSize: 20,
        maxOutputReportSize: 20,
        maxFeatureReportSize: 1,
        serialNumber: "347539823234"
    )
    let device = MouseDevice(
        id: MouseDeviceID.logitech(info: info, devIdx: 0x01),
        vendor: .logitech,
        modelName: "PRO X 2",
        connection: .receiver,
        online: true
    )
    return LogitechMouseDriver(
        client: HIDPPClient(transport: transport),
        devIdx: 0x01,
        device: device
    )
}

@Suite("M2 onboard profile reads")
struct M2OnboardTests {
    @Test("CRC-CCITT matches the Logitech check value")
    func testCRC() {
        let bytes = Array("123456789".utf8)
        #expect(HIDPPCodec.crcCCITT(bytes) == 0x29B1)
    }

    @Test("fn0, fn4, fn11, the directory, and a profile sector decode")
    func testConstructedDecoding() throws {
        let info = try HIDPPCodec.decodeOnboardProfilesInfo(payload: sampleInfo())
        #expect(info.memoryModelID == 0x01)
        #expect(info.profileFormatID == 0x03)
        #expect(info.profileCount == 2)
        #expect(info.romProfileCount == 1)
        #expect(info.buttonCount == 5)
        #expect(info.sectorCount == 8)
        #expect(info.sectorSize == 32)
        #expect(info.hasGShift == true)
        #expect(info.hasDPIShift == true)
        #expect(info.wireless == true)
        #expect(info.corded == false)

        let current = try HIDPPCodec.decodeCurrentProfile(payload: [0x00, 0x00, 0x00])
        #expect(current.unknown == 0)
        #expect(current.profileIndex == 0)
        #expect(try HIDPPCodec.decodeCurrentDpiIndex(payload: [0x01]) == 1)

        let sectors = sampleSectors()
        let directory = HIDPPCodec.decodeProfileDirectory(data: sectors[0x0000] ?? [], profileCount: 2)
        #expect(directory.map(\.sector) == [0x0001, 0x0002])
        #expect(directory.map(\.enabled) == [true, false])

        let dpi = try HIDPPCodec.decodeOnboardProfileDPI(data: sectors[0x0001] ?? [])
        #expect(dpi.defaultSlot == 1)
        #expect(dpi.shiftSlot == 0)
        #expect(dpi.slots == [400, 800, 1200, 2400, 0])
        let record = OnboardSectorRecord.assemble(
            sector: 0x0001,
            sectorSize: 32,
            chunks: stride(from: 0, to: 32, by: 16).map { offset in
                (offset, Array((sectors[0x0001] ?? [])[offset..<offset + 16]))
            }
        )
        #expect(record.crcMatches == true)
    }

    @Test("fn4's two bytes are a sector number, and reads put the enabled current entry first")
    func testProfileIndexInterpretation() {
        let directory = [
            directoryEntry(index: 0, sector: 0x0001, enabled: true),
            directoryEntry(index: 1, sector: 0x0002, enabled: true),
            directoryEntry(index: 2, sector: 0x0003, enabled: false),
            directoryEntry(index: 3, sector: 0x0004, enabled: false),
        ]
        let current = OnboardProfileIndexInterpretation.interpret(unknown: 0x00, rawIndex: 0x01, directory: directory)
        #expect(current.sector == 0x0001)
        #expect(current.matchedEntry == 0)
        #expect(OnboardProfileIndexInterpretation.readOrder(directory: directory, interpretation: current) == [0, 1, 2, 3])

        let laterEnabled = OnboardProfileIndexInterpretation.interpret(unknown: 0x00, rawIndex: 0x02, directory: directory)
        #expect(laterEnabled.matchedEntry == 1)
        #expect(OnboardProfileIndexInterpretation.readOrder(directory: directory, interpretation: laterEnabled) == [1, 0, 2, 3])

        let disabledCurrent = OnboardProfileIndexInterpretation.interpret(unknown: 0x00, rawIndex: 0x04, directory: directory)
        #expect(disabledCurrent.matchedEntry == 3)
        #expect(OnboardProfileIndexInterpretation.readOrder(directory: directory, interpretation: disabledCurrent) == [0, 1, 3, 2])

        let rom = OnboardProfileIndexInterpretation.interpret(unknown: 0x01, rawIndex: 0x01, directory: directory)
        #expect(rom.sector == 0x0101)
        #expect(rom.matchedEntry == nil)
        #expect(OnboardProfileIndexInterpretation.readOrder(directory: directory, interpretation: rom) == [0, 1, 2, 3])
    }

    @Test("memoryRead offsets include the unaligned tail and stay inside the sector")
    func testReadOffsets() {
        #expect(OnboardMemoryGate.readOffsets(sectorSize: 256) == Array(stride(from: 0, to: 256, by: 16)))
        #expect(OnboardMemoryGate.readOffsets(sectorSize: 32) == [0, 16])
        #expect(OnboardMemoryGate.readOffsets(sectorSize: 20) == [0, 4])
        #expect(OnboardMemoryGate.readOffsets(sectorSize: 255) == Array(stride(from: 0, through: 224, by: 16)) + [239])
        #expect(OnboardMemoryGate.readOffsets(sectorSize: 15).isEmpty)
        #expect(OnboardMemoryGate.readOffsets(sectorSize: 10).isEmpty)
    }

    @Test("memoryRead rejects an unknown sector, a bad offset, and the 65th read")
    func testMemoryReadBounds() throws {
        var gate = OnboardMemoryGate(allowedSectors: [0x0000], sectorSize: 32)
        #expect(throws: HIDPPError.onboardSectorNotAllowed(sector: 0x0009)) {
            try gate.authorize(sector: 0x0009, offset: 0)
        }
        #expect(throws: HIDPPError.onboardOffsetOutOfRange(offset: 32, sectorSize: 32)) {
            try gate.authorize(sector: 0x0000, offset: 32)
        }
        #expect(throws: HIDPPError.onboardOffsetMisaligned(offset: 8)) {
            try gate.authorize(sector: 0x0000, offset: 8)
        }
        #expect(throws: HIDPPError.onboardOffsetOutOfRange(offset: -16, sectorSize: 32)) {
            try gate.authorize(sector: 0x0000, offset: -16)
        }
        var wide = OnboardMemoryGate(allowedSectors: [0x0000], sectorSize: 0x20000)
        #expect(throws: HIDPPError.onboardOffsetOutOfRange(offset: 0x10000, sectorSize: 0x20000)) {
            try wide.authorize(sector: 0x0000, offset: 0x10000)
        }
        var tiny = OnboardMemoryGate(allowedSectors: [0x0000], sectorSize: 10)
        #expect(throws: HIDPPError.onboardOffsetOutOfRange(offset: 0, sectorSize: 10)) {
            try tiny.authorize(sector: 0x0000, offset: 0)
        }
        var tail = OnboardMemoryGate(allowedSectors: [0x0000], sectorSize: 255)
        try tail.authorize(sector: 0x0000, offset: 239)
        #expect(tail.completedReads == 1)
        #expect(throws: HIDPPError.onboardOffsetOutOfRange(offset: 240, sectorSize: 255)) {
            try tail.authorize(sector: 0x0000, offset: 240)
        }
        let window = HIDPPError.onboardOffsetOutOfRange(offset: 240, sectorSize: 255)
        #expect(window.localizedDescription.contains("16-byte read window"))
        for error in [
            HIDPPError.onboardSectorNotAllowed(sector: 0x0009),
            HIDPPError.onboardOffsetOutOfRange(offset: 240, sectorSize: 255),
            HIDPPError.onboardOffsetMisaligned(offset: 8),
            HIDPPError.onboardReadBudgetExceeded(completedReads: 64, sector: 0x0000, offset: 0),
        ] {
            #expect(CLIExitCode.code(for: error) == 4)
        }
        #expect(gate.completedReads == 0)
        for _ in 0..<64 {
            try? gate.authorize(sector: 0x0000, offset: 0)
        }
        #expect(gate.completedReads == 64)
        #expect(throws: HIDPPError.onboardReadBudgetExceeded(completedReads: 64, sector: 0x0000, offset: 0)) {
            try gate.authorize(sector: 0x0000, offset: 0)
        }
        #expect(gate.completedReads == 64)
    }

    @Test("The 0x8100 reads stay allowed, fn12 is a write, and the other writes are not")
    func testOnboardWhitelist() throws {
        for function in [UInt8(0), 4, 5, 11] {
            try HIDPPWhitelist.validate(featureID: 0x8100, function: function)
            #expect(HIDPPWhitelist.entry(featureID: 0x8100, function: function)?.access == .read)
        }
        #expect(HIDPPWhitelist.entry(featureID: 0x8100, function: 12)?.access == .write)
        for function in [UInt8(1), 3, 6, 7, 8] {
            #expect(throws: HIDPPError.disallowedCommand(featureID: 0x8100, function: function)) {
                try HIDPPWhitelist.validate(featureID: 0x8100, function: function)
            }
        }
        #expect(HIDPPWhitelist.entries.filter { $0.access == .write }.map(\.function) == [6, 12])
        #expect(HIDPPWhitelist.entries.filter { $0.access == .write }.map(\.featureID) == [0x2202, 0x8100])
        let encoded = try HIDPPCodec.encodeRequest(
            HIDPPRequest(
                devIdx: 0x01,
                featIdx: 0x0D,
                featureID: 0x8100,
                function: 5,
                swid: 0x0A,
                parameters: [0x00, 0x01, 0x00, 0x10]
            )
        )
        #expect(encoded == [
            0x11, 0x01, 0x0D, 0x5A,
            0x00, 0x01, 0x00, 0x10,
            0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        ])
    }

    @Test("A constructed device reports both profiles, and 800 and 1600 land in different slots")
    func testConstructedRead() throws {
        let sectors = sampleSectors()
        let transport = OnboardScriptedTransport { request in
            onboardReplies(request, sectors: sectors, info: sampleInfo(), profileIndex: 0x01)
        }
        let config = try makeDriver(transport).readOnboard()
        #expect(config.mode == .onboard)
        #expect(config.modeRaw == 0x01)
        #expect(config.profileIndex.sector == 0x0001)
        #expect(config.profileIndex.matchedEntry == 0)
        #expect(config.currentDPIIndex == 1)
        #expect(config.directoryTrusted == true)
        #expect(config.profiles.map(\.slots) == [
            [400, 800, 1200, 2400, 0],
            [1600, 3200, 0, 0, 0],
        ])
        #expect(config.profiles.map(\.crcMatches) == [true, true])
        #expect(config.sectors.allSatisfy { $0.crcMatches == true })
        let eightHundred = config.dpiHits.filter { $0.dpi == 800 }
        #expect(eightHundred.map(\.directoryIndex) == [0])
        #expect(eightHundred.map(\.slot) == [1])
        #expect(eightHundred.first?.roles == ["slot", "default", "current"])
        let sixteenHundred = config.dpiHits.filter { $0.dpi == 1600 }
        #expect(sixteenHundred.map(\.directoryIndex) == [1])
        #expect(sixteenHundred.map(\.slot) == [0])
        #expect(config.readStop == nil)
        #expect(config.readsCompleted == 6)
        let functions = transport.sentPackets.filter { $0.count >= 4 && $0[2] == 0x0D }.map { $0[3] >> 4 }
        #expect(functions.filter { $0 == 5 }.count == 6)
        for forbidden in [UInt8(1), 3, 6, 7, 8, 12] {
            #expect(functions.contains(forbidden) == false)
        }
        #expect(transport.sentPackets.contains { $0.count >= 4 && $0[2] == 0x09 && ($0[3] >> 4) == 6 } == false)
    }

    @Test("A rejected tail read still follows directory entries in the prefix")
    func testPrefixDirectoryIsFollowed() throws {
        let profile = sectorWithCRC([
            0x02, 0x00, 0x01,
            0x20, 0x03,
            0x40, 0x06,
            0x00, 0x00,
            0x00, 0x00,
            0x00, 0x00,
        ], sectorSize: 32)
        let directoryPrefix: [UInt8] = [0x00, 0x01, 0x01, 0x00] + Array(repeating: 0xFF, count: 12)
        let transport = OnboardScriptedTransport { request in
            let function = request[3] >> 4
            if request[2] == 0x0D && function == 5 && request[4] == 0 && request[5] == 0 && request[7] != 0 {
                var packet = [UInt8](repeating: 0, count: 20)
                packet[0] = 0x11
                packet[1] = request[1]
                packet[2] = 0xFF
                packet[3] = 0x0D
                packet[4] = request[3]
                packet[5] = 0x02
                return [packet]
            }
            return onboardReplies(
                request,
                sectors: [0x0000: directoryPrefix + Array(repeating: 0xFF, count: 16), 0x0001: profile],
                info: sampleInfo(profileCount: 1)
            )
        }
        let config = try makeDriver(transport).readOnboard()
        #expect(config.directoryTrusted == false)
        #expect(config.directoryFollowed == true)
        #expect(config.directory.map(\.sector) == [0x0001])
        #expect(config.profiles.map(\.slots) == [[800, 1600, 0, 0, 0]])
        #expect(config.byteHits.contains { $0.dpi == 800 && $0.sector == 0x0001 && $0.littleEndian })
        #expect(config.byteHits.contains { $0.dpi == 1600 && $0.sector == 0x0001 && $0.littleEndian })
    }

    @Test("A directory with a bad CRC does not open the sectors it names")
    func testUntrustedDirectoryDoesNotWalk() throws {
        var directory = sectorWithCRC([0x00, 0x09, 0x01, 0x00], sectorSize: 32)
        directory[30] ^= 0xFF
        let info = sampleInfo(profileCount: 1)
        let transport = OnboardScriptedTransport { request in
            onboardReplies(request, sectors: [0x0000: directory], info: info)
        }
        let config = try makeDriver(transport).readOnboard()
        #expect(config.directoryTrusted == false)
        #expect(config.directory.map(\.sector) == [0x0009])
        #expect(config.profiles.isEmpty)
        #expect(config.sectors.map(\.sector) == [0x0000])
        let memoryReads = transport.sentPackets.filter { $0.count >= 8 && $0[2] == 0x0D && ($0[3] >> 4) == 5 }
        #expect(memoryReads.allSatisfy { $0[4] == 0 && $0[5] == 0 })
    }

    @Test("The 65th memory read stops the walk and is not sent")
    func testReadBudgetStopsTheWalk() throws {
        let sectorSize = 1024
        let directory = sectorWithCRC([0x00, 0x01, 0x01, 0x00], sectorSize: sectorSize)
        let profile = sectorWithCRC([0x01, 0x00, 0x00, 0x20, 0x03], sectorSize: sectorSize)
        let sectors = [UInt16(0x0000): directory, 0x0001: profile]
        let transport = OnboardScriptedTransport { request in
            onboardReplies(request, sectors: sectors, info: sampleInfo(sectorSize: sectorSize, profileCount: 1))
        }
        let config = try makeDriver(transport).readOnboard()
        #expect(config.readsCompleted == 64)
        #expect(config.readStop == OnboardReadStop(completedReads: 64, sector: 0x0001, offset: 0))
        #expect(config.profiles.isEmpty)
        let memoryReads = transport.sentPackets.filter { $0.count >= 8 && $0[2] == 0x0D && ($0[3] >> 4) == 5 }
        #expect(memoryReads.count == 64)
        #expect(memoryReads.allSatisfy { $0[4] == 0 && $0[5] == 0 })
    }

    @Test("A HID++ 2.0 error from dpi set is exit code 6 and does not switch onboard mode")
    func testDeviceRejectedWrite() throws {
        let transport = OnboardScriptedTransport { request in
            rejectedDPIResponses(request)
        }
        let driver = makeDriver(transport)
        let rejected = HIDPPError.deviceRejectedWrite(
            code: 0x05,
            name: "LOGITECH_INTERNAL",
            onboardMode: .onboard,
            onboardModeRaw: 0x01,
            suggestHostMode: true
        )
        #expect(throws: rejected) {
            _ = try driver.setDPI(800)
        }
        #expect(CLIExitCode.code(for: rejected) == 6)
        #expect(rejected.localizedDescription == "设备拒绝（HID++ 0x05）；当前板载模式 onboard，主机设置的 DPI 可能需要先切换到主机模式")
        let functions = transport.sentPackets.filter { $0.count >= 4 && $0[2] == 0x0D }.map { $0[3] >> 4 }
        #expect(functions.contains(1) == false)
        #expect(functions.contains(3) == false)
        #expect(transport.sentPackets.filter { $0.count >= 4 && $0[2] == 0x09 && ($0[3] >> 4) == 6 }.count == 1)
    }

    @Test("Captured GPW3 onboard bytes: format 0x07 is not decoded, and 800 and 1600 are in the prefix")
    func testCapturedGPW3Onboard() throws {
        // 真机样例，2026-11-30，PRO X 2。fn0 长报文参数区。
        let info = try HIDPPCodec.decodeOnboardProfilesInfo(payload: [
            0x01, 0x07, 0x01, 0x05, 0x01, 0x05, 0x10, 0x00, 0xFF, 0x0A, 0x04, 0x00, 0x00, 0x00, 0x00, 0x00,
        ])
        #expect(info.memoryModelID == 0x01)
        #expect(info.profileFormatID == 0x07)
        #expect(info.profileFormatSupported == false)
        #expect(info.profileCount == 5)
        #expect(info.romProfileCount == 1)
        #expect(info.sectorCount == 16)
        #expect(info.sectorSize == 255)
        #expect(info.hasGShift == true)
        #expect(info.hasDPIShift == true)
        #expect(info.corded == true)
        #expect(info.wireless == true)

        let current = try HIDPPCodec.decodeCurrentProfile(payload: [0x00, 0x01])
        #expect(current.profileIndex == 1)
        #expect(try HIDPPCodec.decodeCurrentDpiIndex(payload: [0x00]) == 0)

        let directory = HIDPPCodec.decodeProfileDirectory(
            data: [
                0x00, 0x01, 0x01, 0xFF,
                0x00, 0x02, 0x00, 0xFF,
                0x00, 0x03, 0x00, 0xFF,
                0x00, 0x04, 0x00, 0xFF,
                0x00, 0x05, 0x00, 0xFF,
                0xFF, 0xFF, 0xFF, 0xFF,
            ],
            profileCount: 5
        )
        #expect(directory.map(\.sector) == [0x0001, 0x0002, 0x0003, 0x0004, 0x0005])
        #expect(directory.map(\.enabled) == [true, false, false, false, false])
        let index = OnboardProfileIndexInterpretation.interpret(unknown: 0x00, rawIndex: 0x01, directory: directory)
        #expect(index.sector == 0x0001)
        #expect(index.matchedEntry == 0)
        let rom = OnboardProfileIndexInterpretation.interpret(unknown: 0x01, rawIndex: 0x01, directory: directory)
        #expect(rom.sector == 0x0101)
        #expect(rom.matchedEntry == nil)

        // 扇区 0x0001/0x0002/0x0003 的前 33 字节相同。0x02 把重复的小端 DPI 隔开。
        let prefix: [UInt8] = [
            0x03, 0x03, 0x00, 0x00,
            0x20, 0x03, 0x20, 0x03, 0x02,
            0xB0, 0x04, 0xB0, 0x04, 0x02,
            0x40, 0x06, 0x40, 0x06, 0x02,
            0x60, 0x09, 0x60, 0x09, 0x02,
            0x80, 0x0C, 0x80, 0x0C, 0x02,
            0x00, 0x00, 0x00, 0x00,
        ]
        let record = OnboardSectorRecord.assemble(
            sector: 0x0001,
            sectorSize: 255,
            chunks: [(0, Array(prefix.prefix(16))), (16, Array(prefix.dropFirst(16)))]
        )
        #expect(record.complete == false)
        #expect(record.crcMatches == nil)
        let directoryNoise = OnboardSectorRecord.assemble(
            sector: 0x0000,
            sectorSize: 32,
            chunks: [(0, [0x20, 0x03] + Array(repeating: 0, count: 14)), (16, Array(repeating: 0, count: 16))]
        )
        let hits = HIDPPCodec.bytePatternHits(values: [800, 1600], sectors: [directoryNoise, record])
        #expect(hits.allSatisfy { $0.littleEndian && $0.sector != 0x0000 })
        #expect(hits.filter { $0.dpi == 800 }.map(\.offset) == [4, 6])
        #expect(hits.filter { $0.dpi == 1600 }.map(\.offset) == [14, 16])
    }

    @Test("Captured GPW3 r4 sector 0x0001 is complete and its CRC matches")
    func testCapturedGPW3FullSector() {
        // 2026-11-30 r4 onboard read. Sectors 0x0001, 0x0002, and 0x0003 matched, including the CRC.
        let captured: [UInt8] = [
            0x03, 0x03, 0x00, 0x00, 0x20, 0x03, 0x20, 0x03, 0x02, 0xB0, 0x04, 0xB0,
            0x04, 0x02, 0x40, 0x06, 0x40, 0x06, 0x02, 0x60, 0x09, 0x60, 0x09, 0x02,
            0x80, 0x0C, 0x80, 0x0C, 0x02, 0x00, 0x00, 0x00, 0x00, 0xFF, 0x00, 0xFF,
            0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0x3C, 0x00, 0x2C, 0x01,
            0x80, 0x01, 0x00, 0x01, 0x80, 0x01, 0x00, 0x02, 0x80, 0x01, 0x00, 0x04,
            0x80, 0x01, 0x00, 0x08, 0x80, 0x01, 0x00, 0x10, 0xFF, 0xFF, 0xFF, 0xFF,
            0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF, 0xFF,
            0xFF, 0xFF, 0xFF, 0xFF, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1F, 0x40,
            0x00, 0x00, 0x00, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1F, 0x40, 0x00,
            0x00, 0x00, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1F, 0x40, 0x32, 0x00,
            0x00, 0x03, 0x00, 0x00, 0x00, 0x00, 0x00, 0x1F, 0x40, 0x32, 0x00, 0x00,
            0x03, 0x84, 0xDB,
        ]
        #expect(captured.count == 255)
        var chunks: [(offset: Int, bytes: [UInt8])] = []
        for offset in OnboardMemoryGate.readOffsets(sectorSize: 255) {
            chunks.append((offset, Array(captured[offset..<min(offset + 16, captured.count)])))
        }
        let record = OnboardSectorRecord.assemble(sector: 0x0001, sectorSize: 255, chunks: chunks)
        #expect(record.complete == true)
        #expect(record.conflictOffsets.isEmpty)
        #expect(record.crcMatches == true)
        #expect(record.data == captured)
    }

    @Test("onboard parsing accepts dump and device, and does not invent a dump directory")
    func testOnboardParsing() throws {
        #expect(try CLIParser.parse(["minamouse-cli", "onboard", "--verbose", "--json"])
            == .onboard(deviceID: nil, dumpDir: nil, json: true, verbose: true))
        #expect(try CLIParser.parse(["minamouse-cli", "onboard", "--dump", "outputs/M2/r3_onboard", "--device=abc"])
            == .onboard(deviceID: "abc", dumpDir: "outputs/M2/r3_onboard", json: false, verbose: false))
        #expect(throws: CLIParseError.missingOptionValue("--dump")) {
            _ = try CLIParser.parse(["minamouse-cli", "onboard", "--dump"])
        }
        #expect(try CLIParser.parse(["minamouse-cli", "onboard", "--dump=outputs/M2/r4_tmp/eq"])
            == .onboard(deviceID: nil, dumpDir: "outputs/M2/r4_tmp/eq", json: false, verbose: false))
        #expect(throws: CLIParseError.missingOptionValue("--dump")) {
            _ = try CLIParser.parse(["minamouse-cli", "onboard", "--dump="])
        }
    }

    @Test("Overlapping chunks keep the first byte, and a disagreement makes the CRC untrusted")
    func testOverlapAssembly() {
        let full = sectorWithCRC([0x01, 0x02, 0x03, 0x04, 0x05, 0x06], sectorSize: 20)
        let agreed = OnboardSectorRecord.assemble(
            sector: 0x0001,
            sectorSize: 20,
            chunks: [(0, Array(full[0..<16])), (4, Array(full[4..<20]))]
        )
        #expect(agreed.complete == true)
        #expect(agreed.conflictOffsets.isEmpty)
        #expect(agreed.data == full)
        #expect(agreed.crcMatches == true)

        var overlap = Array(full[4..<20])
        overlap[0] ^= 0xFF
        let disagreed = OnboardSectorRecord.assemble(
            sector: 0x0001,
            sectorSize: 20,
            chunks: [(0, Array(full[0..<16])), (4, overlap)]
        )
        #expect(disagreed.complete == true)
        #expect(disagreed.conflictOffsets == [4])
        #expect(disagreed.data[4] == full[4])
        #expect(disagreed.crcMatches == nil)
    }

    @Test("A conflicting directory sector is not trusted and does not open profile sectors")
    func testDirectoryConflictIsNotFollowed() throws {
        let full = sectorWithCRC([0x00, 0x01, 0x01, 0x00], sectorSize: 20)
        let profile = sectorWithCRC([0x02, 0x00, 0x00, 0x20, 0x03], sectorSize: 20)
        let transport = OnboardScriptedTransport { request in
            if request.count >= 8, request[2] == 0x0D, (request[3] >> 4) == 5,
               request[4] == 0, request[5] == 0, request[7] == 4 {
                var flipped = Array(full[4..<20])
                flipped[0] ^= 0xFF
                return [longPacket(
                    devIdx: request[1], featIdx: request[2], function: request[3] >> 4,
                    swid: request[3] & 0x0F, payload: flipped
                )]
            }
            return onboardReplies(
                request,
                sectors: [0x0000: full, 0x0001: profile],
                info: sampleInfo(sectorSize: 20, profileCount: 1),
                profileIndex: 0x01
            )
        }
        let config = try makeDriver(transport).readOnboard()
        #expect(config.directoryTrusted == false)
        #expect(config.directoryFollowed == false)
        #expect(config.sectors.map(\.sector) == [0x0000])
        #expect(config.sectors.first?.conflictOffsets == [4])
        #expect(config.sectors.first?.crcMatches == nil)
        #expect(config.profiles.isEmpty)
    }

    @Test("A timeout while reading a profile sector is not swallowed")
    func testProfileReadTimeout() {
        let sectors = sampleSectors()
        let transport = OnboardScriptedTransport { request in
            if request.count >= 8, request[2] == 0x0D, (request[3] >> 4) == 5, !(request[4] == 0 && request[5] == 0) {
                return []
            }
            return onboardReplies(request, sectors: sectors, info: sampleInfo(), profileIndex: 0x01)
        }
        #expect(throws: HIDPPError.timeout) {
            _ = try makeDriver(transport).readOnboard()
        }
        #expect(CLIExitCode.code(for: HIDPPError.timeout) == 3)
    }

    @Test("Directory entries outside the sector map, sector 0, and duplicates are not read")
    func testDirectoryBoundsAndDedup() throws {
        let directory = sectorWithCRC([
            0x00, 0x01, 0x01, 0x00,
            0x00, 0x00, 0x01, 0x00,
            0x00, 0x09, 0x00, 0x00,
            0x00, 0x01, 0x00, 0x00,
            0x00, 0x02, 0x00, 0x00,
        ], sectorSize: 32)
        let sectors: [UInt16: [UInt8]] = [
            0x0000: directory,
            0x0001: sectorWithCRC([0x02, 0x00, 0x00, 0x20, 0x03], sectorSize: 32),
            0x0002: sectorWithCRC([0x02, 0x00, 0x00, 0x40, 0x06], sectorSize: 32),
        ]
        let transport = OnboardScriptedTransport { request in
            onboardReplies(
                request,
                sectors: sectors,
                info: sampleInfo(profileCount: 5),
                profileIndex: 0x01
            )
        }
        let config = try makeDriver(transport).readOnboard()
        let reads = memoryReadSectors(transport.sentPackets)
        #expect(reads == [0x0000, 0x0000, 0x0001, 0x0001, 0x0002, 0x0002])
        #expect(config.note?.contains("0x0000") == true)
        #expect(config.note?.contains("0x0009") == true)
        #expect(config.sectors.map(\.sector) == [0x0000, 0x0001, 0x0002])
    }

    @Test("The driver reads the enabled current sector before the other entries")
    func testReadOrderOnTheWire() throws {
        let directory = sectorWithCRC([
            0x00, 0x01, 0x01, 0x00,
            0x00, 0x02, 0x01, 0x00,
            0x00, 0x03, 0x00, 0x00,
            0x00, 0x04, 0x00, 0x00,
        ], sectorSize: 32)
        var sectors: [UInt16: [UInt8]] = [0x0000: directory]
        for sector in UInt16(1)...4 {
            sectors[sector] = sectorWithCRC([0x01, 0x00, 0x00], sectorSize: 32)
        }
        let transport = OnboardScriptedTransport { request in
            onboardReplies(
                request,
                sectors: sectors,
                info: sampleInfo(profileCount: 4),
                profileIndex: 0x02
            )
        }
        let config = try makeDriver(transport).readOnboard()
        #expect(config.profileIndex.sector == 0x0002)
        #expect(config.profileIndex.matchedEntry == 1)
        #expect(memoryReadSectors(transport.sentPackets) == [
            0x0000, 0x0000, 0x0002, 0x0002, 0x0001, 0x0001, 0x0003, 0x0003, 0x0004, 0x0004,
        ])
    }

    @Test("HIDPPClient refuses 0x8100 fn1, fn3, fn6, fn7, and fn8, and a fn5 parameter list that is not 4 bytes")
    func testClientRejectsOnboardWritesAndShortMemoryRead() throws {
        let transport = OnboardScriptedTransport { request in
            let function = request[3] >> 4
            if request[2] == 0 && function == 0 {
                return [shortPacket(
                    devIdx: request[1], featIdx: 0, function: 0, swid: request[3] & 0x0F,
                    p0: 0x0D, p1: 0, p2: 0
                )]
            }
            return []
        }
        let client = HIDPPClient(transport: transport)
        _ = try client.sendRequest(
            HIDPPRequest(devIdx: 0x01, featIdx: 0x00, featureID: 0x0000, function: 0, params: (0x81, 0x00, 0x00))
        )
        let tx = transport.sentPackets.count
        for function in [UInt8(1), 3, 6, 7, 8] {
            #expect(throws: HIDPPError.disallowedCommand(featureID: 0x8100, function: function)) {
                _ = try client.sendRequest(
                    HIDPPRequest(
                        devIdx: 0x01,
                        featIdx: 0x0D,
                        featureID: 0x8100,
                        function: function,
                        parameters: [0x00, 0x00, 0x00, 0x00]
                    )
                )
            }
        }
        for parameters in [[UInt8](), [0x00], [0x00, 0x01, 0x00], [0x00, 0x00, 0x00, 0x00, 0x00]] {
            #expect(throws: HIDPPError.malformedPacket("memoryRead requires 4 parameter bytes")) {
                _ = try client.sendRequest(
                    HIDPPRequest(
                        devIdx: 0x01,
                        featIdx: 0x0D,
                        featureID: 0x8100,
                        function: 5,
                        parameters: parameters
                    )
                )
            }
        }
        #expect(transport.sentPackets.count == tx)
        #expect(throws: HIDPPError.timeout) {
            _ = try client.sendRequest(
                HIDPPRequest(
                    devIdx: 0x01,
                    featIdx: 0x0D,
                    featureID: 0x8100,
                    function: 5,
                    parameters: [0x00, 0x00, 0x00, 0x00]
                )
            )
        }
        #expect(transport.sentPackets.count == tx + 1)
    }

    @Test("dpi set timeout stays exit code 3, and host or unknown mode omit the switch hint")
    func testDPISetTimeoutAndModeText() throws {
        let timeoutTransport = OnboardScriptedTransport { rejectedDPIResponses($0, writeTimesOut: true) }
        #expect(throws: HIDPPError.timeout) {
            _ = try makeDriver(timeoutTransport).setDPI(800)
        }
        #expect(CLIExitCode.code(for: HIDPPError.timeout) == 3)

        let hostTransport = OnboardScriptedTransport { rejectedDPIResponses($0, onboardModeByte: 0x02) }
        let host = HIDPPError.deviceRejectedWrite(
            code: 0x05,
            name: "LOGITECH_INTERNAL",
            onboardMode: .host,
            onboardModeRaw: 0x02,
            suggestHostMode: true
        )
        #expect(throws: host) {
            _ = try makeDriver(hostTransport).setDPI(800)
        }
        #expect(host.localizedDescription == "设备拒绝（HID++ 0x05）；当前板载模式 host")

        let unknownTransport = OnboardScriptedTransport { rejectedDPIResponses($0, onboardFeatureIndex: 0x00) }
        let unknown = HIDPPError.deviceRejectedWrite(
            code: 0x05,
            name: "LOGITECH_INTERNAL",
            onboardMode: nil,
            onboardModeRaw: nil,
            suggestHostMode: true
        )
        #expect(throws: unknown) {
            _ = try makeDriver(unknownTransport).setDPI(800)
        }
        #expect(unknown.localizedDescription == "设备拒绝（HID++ 0x05）；当前板载模式 unknown")
    }

    @Test("OnboardDumpWriter round-trips sector bytes under outputs/M2/r4_tmp")
    func testDumpRoundTrip() throws {
        let data = sectorWithCRC([0x11, 0x22, 0x33, 0x44], sectorSize: 32)
        let record = OnboardSectorRecord.assemble(
            sector: 0x0001,
            sectorSize: 32,
            chunks: [(0, Array(data[0..<16])), (16, Array(data[16..<32]))]
        )
        let dir = "outputs/M2/r4_tmp/dump_roundtrip"
        try OnboardDumpWriter.write(sectors: [record], to: dir)
        let text = try String(contentsOfFile: dir + "/sector_0001.hex", encoding: .utf8)
        #expect(text == HexFormat.spacedHex(record.data) + "\n")
        let parsed = text.split(whereSeparator: \.isWhitespace).compactMap { UInt8($0, radix: 16) }
        #expect(parsed == record.data)
    }

    @Test("The DPI index gate sends nothing unless mode, slot, length, permit, and target all match")
    func testDPIIndexWriteGate() throws {
        let (unread, unreadTransport) = makeIndexClient()
        try resolveIndexFeature(unread)
        let txUnread = unreadTransport.sentPackets.count
        #expect(throws: HIDPPError.dpiIndexModeNotRead(devIdx: 0x01)) {
            _ = try unread.sendRequest(indexWrite(2), writePermit: .dpiIndexSet)
        }
        #expect(unreadTransport.sentPackets.count == txUnread)

        let (host, hostTransport) = makeIndexClient()
        try prepareDPIIndex(host, mode: 0x02, index: 0)
        let txHost = hostTransport.sentPackets.count
        #expect(throws: HIDPPError.dpiIndexModeNotOnboard(devIdx: 0x01, modeRaw: 0x02)) {
            _ = try host.sendRequest(indexWrite(2), writePermit: .dpiIndexSet)
        }
        #expect(hostTransport.sentPackets.count == txHost)

        let (unknown, unknownTransport) = makeIndexClient()
        try prepareDPIIndex(unknown, mode: 0x07, index: 0)
        let txUnknown = unknownTransport.sentPackets.count
        #expect(throws: HIDPPError.dpiIndexModeNotOnboard(devIdx: 0x01, modeRaw: 0x07)) {
            _ = try unknown.sendRequest(indexWrite(2), writePermit: .dpiIndexSet)
        }
        #expect(unknownTransport.sentPackets.count == txUnknown)

        let (noSlot, noSlotTransport) = makeIndexClient()
        try resolveIndexFeature(noSlot)
        try readIndexMode(noSlot, 0x01)
        let txNoSlot = noSlotTransport.sentPackets.count
        #expect(throws: HIDPPError.dpiIndexNotRead(devIdx: 0x01)) {
            _ = try noSlot.sendRequest(indexWrite(2), writePermit: .dpiIndexSet)
        }
        #expect(noSlotTransport.sentPackets.count == txNoSlot)

        let (badLength, badLengthTransport) = makeIndexClient()
        try prepareDPIIndex(badLength, mode: 0x01, index: 0)
        let txLength = badLengthTransport.sentPackets.count
        for request in [indexWrite(2, extra: [0x00, 0x00]), indexWrite(2, extra: [0x00]), indexWrite(2, empty: true)] {
            #expect(throws: HIDPPError.malformedPacket("setCurrentDpiIndex requires 1 parameter byte")) {
                _ = try badLength.sendRequest(request, writePermit: .dpiIndexSet)
            }
        }
        #expect(badLengthTransport.sentPackets.count == txLength)

        let (tooHigh, tooHighTransport) = makeIndexClient()
        try prepareDPIIndex(tooHigh, mode: 0x01, index: 0)
        let txHigh = tooHighTransport.sentPackets.count
        #expect(throws: HIDPPError.dpiIndexOutOfRange(index: 5)) {
            _ = try tooHigh.sendRequest(indexWrite(5), writePermit: .dpiIndexSet)
        }
        #expect(tooHighTransport.sentPackets.count == txHigh)
        #expect(CLIExitCode.code(for: HIDPPError.dpiIndexOutOfRange(index: 5)) == 5)

        let (same, sameTransport) = makeIndexClient()
        try prepareDPIIndex(same, mode: 0x01, index: 2)
        let txSame = sameTransport.sentPackets.count
        #expect(throws: HIDPPError.dpiIndexUnchanged(index: 2)) {
            _ = try same.sendRequest(indexWrite(2), writePermit: .dpiIndexSet)
        }
        #expect(sameTransport.sentPackets.count == txSame)

        let (noPermit, noPermitTransport) = makeIndexClient()
        try prepareDPIIndex(noPermit, mode: 0x01, index: 0)
        let txPermit = noPermitTransport.sentPackets.count
        #expect(throws: HIDPPError.writeNotPermitted(featureID: 0x8100, function: 12)) {
            _ = try noPermit.sendRequest(indexWrite(2))
        }
        #expect(throws: HIDPPError.writeNotPermitted(featureID: 0x8100, function: 12)) {
            _ = try noPermit.sendRequest(indexWrite(2), writePermit: .dpiSet)
        }
        #expect(noPermitTransport.sentPackets.count == txPermit)

        let (wrongPermit, wrongPermitTransport) = makeIndexClient()
        try resolveIndexFeature(wrongPermit, featureBytes: (0x22, 0x02))
        let txWrong = wrongPermitTransport.sentPackets.count
        #expect(throws: HIDPPError.writeNotPermitted(featureID: 0x2202, function: 6)) {
            _ = try wrongPermit.sendRequest(
                HIDPPRequest(
                    devIdx: 0x01,
                    featIdx: 0x07,
                    featureID: 0x2202,
                    function: 6,
                    parameters: [0x00, 0x03, 0x20, 0x00, 0x00, 0x00]
                ),
                writePermit: .dpiIndexSet
            )
        }
        #expect(wrongPermitTransport.sentPackets.count == txWrong)

        let (forbidden, forbiddenTransport) = makeIndexClient()
        for function in [UInt8(1), 3, 6, 7, 8] {
            #expect(throws: HIDPPError.disallowedCommand(featureID: 0x8100, function: function)) {
                _ = try forbidden.sendRequest(
                    HIDPPRequest(
                        devIdx: 0x01,
                        featIdx: 0x0B,
                        featureID: 0x8100,
                        function: function,
                        parameters: [0x00]
                    ),
                    writePermit: .dpiIndexSet
                )
            }
        }
        #expect(forbiddenTransport.sentPackets.isEmpty)

        let (ready, readyTransport) = makeIndexClient()
        try prepareDPIIndex(ready, mode: 0x01, index: 0)
        let txReady = readyTransport.sentPackets.count
        _ = try ready.sendRequest(indexWrite(2), writePermit: .dpiIndexSet)
        #expect(readyTransport.sentPackets.last == [0x10, 0x01, 0x0B, 0xCA, 0x02, 0x00, 0x00])
        _ = try ready.sendRequest(indexWrite(4), writePermit: .dpiIndexSet)
        #expect(readyTransport.sentPackets.last == [0x10, 0x01, 0x0B, 0xCA, 0x04, 0x00, 0x00])
        #expect(readyTransport.sentPackets.count == txReady + 2)

        _ = try ready.sendRequest(
            HIDPPRequest(devIdx: 0x01, featIdx: 0, featureID: 0, function: 1, params: (0, 0, 0xAA))
        )
        try resolveIndexFeature(ready)
        let txReset = readyTransport.sentPackets.count
        #expect(throws: HIDPPError.dpiIndexModeNotRead(devIdx: 0x01)) {
            _ = try ready.sendRequest(indexWrite(2), writePermit: .dpiIndexSet)
        }
        #expect(readyTransport.sentPackets.count == txReset)
    }

    @Test("dpi index set reads mode, slot, and DPI, and encodes fn12 with the runtime feature index")
    func testDPIIndexSetFlow() throws {
        let script = DPIIndexScript()
        let (driver, transport) = makeIndexDriver(script)
        let state = try driver.readDPIIndex()
        #expect(state.mode == .onboard)
        #expect(state.modeRaw == 0x01)
        #expect(state.index == 0)
        #expect(state.dpi == 800)
        #expect(indexedCommands(transport.sentPackets, script: script) == commands([
            (script.onboardFeat, 2), (script.onboardFeat, 11), (script.dpiFeat, 5),
        ]))

        let dryScript = DPIIndexScript()
        let (dryDriver, dryTransport) = makeIndexDriver(dryScript)
        let preview = try dryDriver.previewSetDPIIndex(2)
        #expect(preview.dryRun == true)
        #expect(preview.unchanged == false)
        #expect(preview.previousIndex == 0)
        #expect(preview.previousDPI == 800)
        #expect(preview.requested == 2)
        #expect(preview.readbackIndex == nil)
        #expect(preview.requestBytes == [0x10, 0x01, dryScript.onboardFeat, 0xCA, 0x02, 0x00, 0x00])
        #expect(indexedCommands(dryTransport.sentPackets, script: dryScript) == commands([
            (dryScript.onboardFeat, 2), (dryScript.onboardFeat, 11), (dryScript.dpiFeat, 5),
        ]))
        #expect(CLIExitCode.code(for: preview) == 0)

        let writeScript = DPIIndexScript()
        let (writeDriver, writeTransport) = makeIndexDriver(writeScript)
        let written = try writeDriver.setDPIIndex(2)
        #expect(written.readbackIndex == 2)
        #expect(written.readbackDPI == 1600)
        #expect(written.previousIndex == 0)
        #expect(written.previousDPI == 800)
        #expect(written.requestBytes == [0x10, 0x01, writeScript.onboardFeat, 0xCA, 0x02, 0x00, 0x00])
        #expect(indexedCommands(writeTransport.sentPackets, script: writeScript) == commands([
            (writeScript.onboardFeat, 2),
            (writeScript.onboardFeat, 11),
            (writeScript.dpiFeat, 5),
            (writeScript.onboardFeat, 12),
            (writeScript.onboardFeat, 11),
            (writeScript.dpiFeat, 5),
        ]))
        #expect(writeTransport.sentPackets.filter { $0.count >= 4 && ($0[3] >> 4) == 12 }.count == 1)
        #expect(forbiddenIndexWrites(writeTransport.sentPackets, script: writeScript) == 0)
        #expect(CLIExitCode.code(for: written) == 0)
    }

    @Test("A rejected or mismatched DPI index write does not send another write")
    func testDPIIndexSetRejectionAndReadback() throws {
        let rejectedScript = DPIIndexScript()
        rejectedScript.rejectCode = 0x05
        let (rejectedDriver, rejectedTransport) = makeIndexDriver(rejectedScript)
        let rejected = HIDPPError.deviceRejectedWrite(
            code: 0x05,
            name: "LOGITECH_INTERNAL",
            onboardMode: .onboard,
            onboardModeRaw: 0x01,
            suggestHostMode: false
        )
        #expect(throws: rejected) {
            _ = try rejectedDriver.setDPIIndex(2)
        }
        #expect(CLIExitCode.code(for: rejected) == 6)
        #expect(rejected.localizedDescription == "设备拒绝（HID++ 0x05）；当前板载模式 onboard")
        #expect(rejected.localizedDescription.contains("切换") == false)
        #expect(indexedCommands(rejectedTransport.sentPackets, script: rejectedScript) == commands([
            (rejectedScript.onboardFeat, 2),
            (rejectedScript.onboardFeat, 11),
            (rejectedScript.dpiFeat, 5),
            (rejectedScript.onboardFeat, 12),
        ]))
        #expect(forbiddenIndexWrites(rejectedTransport.sentPackets, script: rejectedScript) == 0)

        let mismatchScript = DPIIndexScript()
        mismatchScript.acceptWithoutApply = true
        let (mismatchDriver, mismatchTransport) = makeIndexDriver(mismatchScript)
        let mismatch = try mismatchDriver.setDPIIndex(2)
        #expect(mismatch.readbackIndex == 0)
        #expect(mismatch.readbackDPI == 800)
        #expect(CLIExitCode.code(for: mismatch) == 7)
        #expect(indexedCommands(mismatchTransport.sentPackets, script: mismatchScript) == commands([
            (mismatchScript.onboardFeat, 2),
            (mismatchScript.onboardFeat, 11),
            (mismatchScript.dpiFeat, 5),
            (mismatchScript.onboardFeat, 12),
            (mismatchScript.onboardFeat, 11),
            (mismatchScript.dpiFeat, 5),
        ]))
        #expect(mismatchTransport.sentPackets.filter { $0.count >= 4 && ($0[3] >> 4) == 12 }.count == 1)
        #expect(forbiddenIndexWrites(mismatchTransport.sentPackets, script: mismatchScript) == 0)

        let sameScript = DPIIndexScript()
        sameScript.index = 2
        let (sameDriver, sameTransport) = makeIndexDriver(sameScript)
        let same = try sameDriver.setDPIIndex(2)
        #expect(same.unchanged == true)
        #expect(same.previousIndex == 2)
        #expect(same.requestBytes.isEmpty)
        #expect(CLIExitCode.code(for: same) == 0)
        #expect(indexedCommands(sameTransport.sentPackets, script: sameScript).contains { $0.function == 12 } == false)

        let hostScript = DPIIndexScript()
        hostScript.mode = 0x02
        let (hostDriver, hostTransport) = makeIndexDriver(hostScript)
        #expect(throws: HIDPPError.dpiIndexModeNotOnboard(devIdx: 0x01, modeRaw: 0x02)) {
            _ = try hostDriver.setDPIIndex(2)
        }
        #expect(indexedCommands(hostTransport.sentPackets, script: hostScript).contains { $0.function == 12 } == false)

        let (earlyDriver, earlyTransport) = makeIndexDriver(DPIIndexScript())
        #expect(throws: HIDPPError.dpiIndexOutOfRange(index: 5)) {
            _ = try earlyDriver.setDPIIndex(5)
        }
        #expect(earlyTransport.sentPackets.isEmpty)
        #expect(CLIExitCode.code(for: HIDPPError.dpiIndexOutOfRange(index: 5)) == 5)
    }
}

private func makeIndexClient() -> (HIDPPClient, OnboardScriptedTransport) {
    let transport = OnboardScriptedTransport { echoingDPIIndexReplies($0) }
    return (HIDPPClient(transport: transport), transport)
}

private func resolveIndexFeature(_ client: HIDPPClient, featureBytes: (UInt8, UInt8) = (0x81, 0x00)) throws {
    _ = try client.sendRequest(
        HIDPPRequest(
            devIdx: 0x01,
            featIdx: 0,
            featureID: 0,
            function: 0,
            params: (featureBytes.0, featureBytes.1, 0)
        )
    )
}

private func readIndexMode(_ client: HIDPPClient, _ mode: UInt8) throws {
    _ = try client.sendRequest(
        HIDPPRequest(devIdx: 0x01, featIdx: 0x0B, featureID: 0x8100, function: 2, params: (mode, 0, 0))
    )
}

private func prepareDPIIndex(_ client: HIDPPClient, mode: UInt8, index: UInt8) throws {
    try resolveIndexFeature(client)
    try readIndexMode(client, mode)
    _ = try client.sendRequest(
        HIDPPRequest(devIdx: 0x01, featIdx: 0x0B, featureID: 0x8100, function: 11, params: (index, 0, 0))
    )
}

private func indexWrite(_ index: UInt8, extra: [UInt8] = [], empty: Bool = false) -> HIDPPRequest {
    HIDPPRequest(
        devIdx: 0x01,
        featIdx: 0x0B,
        featureID: 0x8100,
        function: 12,
        swid: 0x0A,
        parameters: empty ? [] : [index] + extra
    )
}

private func echoingDPIIndexReplies(_ request: [UInt8]) -> [[UInt8]] {
    let dev = request[1]
    let feat = request[2]
    let function = request[3] >> 4
    let swid = request[3] & 0x0F
    if feat == 0 && function == 1 {
        let ping = request.count > 6 ? request[6] : 0
        return [shortPacket(devIdx: dev, featIdx: 0, function: 1, swid: swid, p0: 0x04, p1: 0x02, p2: ping)]
    }
    if feat == 0 && function == 0 {
        let featureID = (UInt16(request[4]) << 8) | UInt16(request[5])
        let index: UInt8
        switch featureID {
        case 0x8100: index = 0x0B
        case 0x2202: index = 0x07
        default: index = 0
        }
        return [shortPacket(devIdx: dev, featIdx: 0, function: 0, swid: swid, p0: index, p1: 0, p2: 0)]
    }
    if feat == 0x0B && (function == 2 || function == 11 || function == 12) {
        let echoed = request.count > 4 ? request[4] : 0
        return [shortPacket(devIdx: dev, featIdx: feat, function: function, swid: swid, p0: echoed, p1: 0, p2: 0)]
    }
    return []
}

private final class DPIIndexScript {
    var mode: UInt8 = 0x01
    var index: UInt8 = 0
    var dpi: UInt16 = 800
    var rejectCode: UInt8?
    var acceptWithoutApply = false
    let onboardFeat: UInt8 = 0x0B
    let dpiFeat: UInt8 = 0x07
}

private func makeIndexDriver(_ script: DPIIndexScript) -> (LogitechMouseDriver, OnboardScriptedTransport) {
    let transport = OnboardScriptedTransport { dpiIndexScriptReplies($0, script: script) }
    return (makeDriver(transport), transport)
}

private func dpiIndexScriptReplies(_ request: [UInt8], script: DPIIndexScript) -> [[UInt8]] {
    let dev = request[1]
    let feat = request[2]
    let function = request[3] >> 4
    let swid = request[3] & 0x0F
    if feat == 0 && function == 0 {
        let featureID = (UInt16(request[4]) << 8) | UInt16(request[5])
        let index: UInt8
        if featureID == 0x8100 {
            index = script.onboardFeat
        } else if featureID == 0x2202 {
            index = script.dpiFeat
        } else {
            index = 0
        }
        return [shortPacket(devIdx: dev, featIdx: 0, function: 0, swid: swid, p0: index, p1: 0, p2: 0)]
    }
    if feat == script.onboardFeat && function == 2 {
        return [shortPacket(devIdx: dev, featIdx: feat, function: function, swid: swid, p0: script.mode, p1: 0, p2: 0)]
    }
    if feat == script.onboardFeat && function == 11 {
        return [shortPacket(devIdx: dev, featIdx: feat, function: function, swid: swid, p0: script.index, p1: 0, p2: 0)]
    }
    if feat == script.onboardFeat && function == 12 {
        if let code = script.rejectCode {
            return [[0x10, dev, 0xFF, feat, request[3], code, 0x00]]
        }
        if !script.acceptWithoutApply, request.count > 4 {
            script.index = request[4]
            script.dpi = 1600
        }
        return [shortPacket(devIdx: dev, featIdx: feat, function: function, swid: swid, p0: 0, p1: 0, p2: 0)]
    }
    if feat == script.dpiFeat && function == 5 {
        let hi = UInt8(script.dpi >> 8)
        let lo = UInt8(script.dpi & 0xFF)
        return [longPacket(
            devIdx: dev,
            featIdx: feat,
            function: function,
            swid: swid,
            payload: [0x00, hi, lo, hi, lo, hi, lo, hi, lo, 0x02]
        )]
    }
    return []
}

private struct IndexedCommand: Equatable {
    let feature: UInt8
    let function: UInt8
}

private func indexedCommands(_ packets: [[UInt8]], script: DPIIndexScript) -> [IndexedCommand] {
    packets.compactMap { packet in
        guard packet.count >= 4 else { return nil }
        let feat = packet[2]
        guard feat == script.onboardFeat || feat == script.dpiFeat else { return nil }
        return IndexedCommand(feature: feat, function: packet[3] >> 4)
    }
}

private func commands(_ pairs: [(UInt8, UInt8)]) -> [IndexedCommand] {
    pairs.map { IndexedCommand(feature: $0.0, function: $0.1) }
}

private func forbiddenIndexWrites(_ packets: [[UInt8]], script: DPIIndexScript) -> Int {
    packets.filter { packet in
        guard packet.count >= 4 else { return false }
        let function = packet[3] >> 4
        if packet[2] == script.dpiFeat && function == 6 { return true }
        if packet[2] == script.onboardFeat && [UInt8(1), 3, 6, 7, 8].contains(function) { return true }
        return false
    }.count
}

private func directoryEntry(index: Int, sector: UInt16, enabled: Bool) -> OnboardDirectoryEntry {
    OnboardDirectoryEntry(
        index: index,
        sector: sector,
        enabledByte: enabled ? 1 : 0,
        enabled: enabled,
        reserved: 0
    )
}

private func memoryReadSectors(_ packets: [[UInt8]]) -> [UInt16] {
    packets.compactMap { packet in
        guard packet.count >= 8, packet[2] == 0x0D, (packet[3] >> 4) == 5 else { return nil }
        return (UInt16(packet[4]) << 8) | UInt16(packet[5])
    }
}

private func rejectedDPIResponses(
    _ request: [UInt8],
    onboardFeatureIndex: UInt8 = 0x0D,
    onboardModeByte: UInt8 = 0x01,
    writeTimesOut: Bool = false
) -> [[UInt8]] {
    let dev = request[1]
    let feat = request[2]
    let function = request[3] >> 4
    let swid = request[3] & 0x0F
    if feat == 0 && function == 0 {
        let featureID = (UInt16(request[4]) << 8) | UInt16(request[5])
        let index: UInt8 = featureID == 0x8100 ? onboardFeatureIndex : 0x09
        return [shortPacket(devIdx: dev, featIdx: 0, function: 0, swid: swid, p0: index, p1: 0, p2: 0)]
    }
    if feat == 0x09 && function == 1 {
        return [shortPacket(devIdx: dev, featIdx: feat, function: function, swid: swid, p0: 0, p1: 0, p2: 0x03)]
    }
    if feat == 0x09 && function == 2 {
        let payload: [UInt8] = [request[4], request[5], request[6], 0x01, 0x90, 0xE0, 0x32, 0x0C, 0x80, 0x00, 0x00]
        return [longPacket(devIdx: dev, featIdx: feat, function: function, swid: swid, payload: payload)]
    }
    if feat == 0x09 && function == 5 {
        return [longPacket(
            devIdx: dev, featIdx: feat, function: function, swid: swid,
            payload: [0x00, 0x01, 0x90, 0x01, 0x90, 0x01, 0x90, 0x01, 0x90, 0x01]
        )]
    }
    if feat == 0x0D && function == 2 {
        return [shortPacket(devIdx: dev, featIdx: feat, function: function, swid: swid, p0: onboardModeByte, p1: 0, p2: 0)]
    }
    if feat == 0x09 && function == 6 {
        if writeTimesOut { return [] }
        var packet = [UInt8](repeating: 0, count: 20)
        packet[0] = 0x11
        packet[1] = dev
        packet[2] = 0xFF
        packet[3] = feat
        packet[4] = request[3]
        packet[5] = 0x05
        return [packet]
    }
    return []
}
