import Foundation
import MinaMouseCLI
import Testing
@testable import MinaMouseCore

@Suite("M5 Razer report codec")
struct M5CodecTests {
    @Test("请求编码的前 8 字节和 CRC 符合实测格式（构造预期，transaction id 来自 PID 配置）")
    func requestBytesMatchTheMeasuredLayout() throws {
        let transaction = try #require(RazerDeviceProfile.transactionID(productID: 0x00E6))
        #expect(transaction == 0x1F)

        let firmware = RazerReportCodec.encode(
            transactionID: transaction, commandClass: 0x00, commandID: 0x81, dataSize: 0x02
        )
        #expect(Array(firmware[0..<8]) == [0x00, 0x1F, 0x00, 0x00, 0x00, 0x02, 0x00, 0x81])
        #expect(firmware[88] == 0x83)

        let battery = RazerReportCodec.encode(
            transactionID: transaction, commandClass: 0x07, commandID: 0x80, dataSize: 0x02
        )
        #expect(Array(battery[0..<8]) == [0x00, 0x1F, 0x00, 0x00, 0x00, 0x02, 0x07, 0x80])
        #expect(battery[88] == 0x85)

        let charging = RazerReportCodec.encode(
            transactionID: transaction, commandClass: 0x07, commandID: 0x84, dataSize: 0x02
        )
        #expect(Array(charging[0..<8]) == [0x00, 0x1F, 0x00, 0x00, 0x00, 0x02, 0x07, 0x84])
        #expect(charging[88] == 0x81)

        let dpi = RazerReportCodec.encode(
            transactionID: transaction,
            commandClass: 0x04,
            commandID: 0x85,
            dataSize: 0x07,
            arguments: [0x00]
        )
        #expect(Array(dpi[0..<8]) == [0x00, 0x1F, 0x00, 0x00, 0x00, 0x07, 0x04, 0x85])
        #expect(dpi[8] == 0x00)
        #expect(dpi[88] == 0x86)

        let storedRead = RazerReportCodec.encode(
            transactionID: transaction,
            commandClass: 0x04,
            commandID: 0x85,
            dataSize: 0x07,
            arguments: [0x01]
        )
        #expect(storedRead[8] == 0x01)
        #expect(storedRead[88] == 0x87)

        #expect(RazerHex.display(firmware) == "00 1F 00 00 00 02 00 81 … crc 83")
    }

    @Test("真机样例能解出固件、电量 93%、未充电和 800 DPI")
    func measuredResponsesDecode() throws {
        let firmware = measuredResponse(
            commandClass: 0x00, commandID: 0x81, dataSize: 0x02, arguments: [0x01, 0x02]
        )
        #expect(firmware[88] == 0x80)
        let firmwareDecoded = try RazerReportCodec.decode(firmware, expectedClass: 0x00, expectedID: 0x81)
        #expect(RazerReportCodec.firmwareVersion(firmwareDecoded.arguments) == "1.2")

        let battery = measuredResponse(
            commandClass: 0x07, commandID: 0x80, dataSize: 0x02, arguments: [0x00, 0xEE]
        )
        #expect(battery[88] == 0x6B)
        let batteryDecoded = try RazerReportCodec.decode(battery, expectedClass: 0x07, expectedID: 0x80)
        let state = RazerReportCodec.battery(raw: batteryDecoded.arguments[1], chargingByte: 0, at: Date(timeIntervalSince1970: 0))
        #expect(state.percentage == 93)
        #expect(state.percentageRaw == 238)
        #expect(state.level == .full)

        let charging = measuredResponse(
            commandClass: 0x07, commandID: 0x84, dataSize: 0x02, arguments: [0x00, 0x00]
        )
        #expect(charging[88] == 0x81)
        let chargingDecoded = try RazerReportCodec.decode(charging, expectedClass: 0x07, expectedID: 0x84)
        #expect(RazerReportCodec.chargingStatus(chargingDecoded.arguments[1]) == .discharging)
        #expect(RazerReportCodec.chargingStatus(1) == .charging)
        #expect(RazerReportCodec.chargingStatus(2) == .unknown)

        let dpi = measuredResponse(
            commandClass: 0x04, commandID: 0x85, dataSize: 0x07,
            arguments: [0x00, 0x03, 0x20, 0x03, 0x20]
        )
        #expect(dpi[88] == 0x86)
        let dpiDecoded = try RazerReportCodec.decode(dpi, expectedClass: 0x04, expectedID: 0x85)
        #expect(RazerReportCodec.dpi(arguments: dpiDecoded.arguments) == (800, 800))

        let stored = measuredResponse(
            commandClass: 0x04, commandID: 0x85, dataSize: 0x07,
            arguments: [0x01, 0x03, 0x20, 0x03, 0x20]
        )
        #expect(stored[88] == 0x87)
        let storedDecoded = try RazerReportCodec.decode(stored, expectedClass: 0x04, expectedID: 0x85)
        #expect(RazerReportCodec.dpi(arguments: storedDecoded.arguments) == (800, 800))
    }

    @Test("CRC、长度、命令不匹配，以及 0x01/0x03/0x04/0x05 都有明确错误")
    func rejectedResponses() throws {
        var broken = measuredResponse(
            commandClass: 0x00, commandID: 0x81, dataSize: 0x02, arguments: [0x01, 0x02]
        )
        broken[88] ^= 0xFF
        #expect(throws: RazerError.badCRC) {
            try RazerReportCodec.decode(broken, expectedClass: 0x00, expectedID: 0x81)
        }
        #expect(throws: RazerError.badLength(89)) {
            try RazerReportCodec.decode(Array(broken.prefix(89)), expectedClass: 0x00, expectedID: 0x81)
        }

        let mismatched = measuredResponse(
            commandClass: 0x00, commandID: 0x82, dataSize: 0x02, arguments: []
        )
        #expect(throws: RazerError.responseMismatch(
            expectedClass: 0x00, expectedID: 0x81, actualClass: 0x00, actualID: 0x82
        )) {
            try RazerReportCodec.decode(mismatched, expectedClass: 0x00, expectedID: 0x81)
        }

        #expect(throws: RazerError.busy) {
            try RazerReportCodec.decode(statusPacket(0x01), expectedClass: 0x07, expectedID: 0x80)
        }
        #expect(throws: RazerError.commandFailed(commandClass: 0x07, commandID: 0x80)) {
            try RazerReportCodec.decode(statusPacket(0x03), expectedClass: 0x07, expectedID: 0x80)
        }
        #expect(throws: RazerError.timeout) {
            try RazerReportCodec.decode(statusPacket(0x04), expectedClass: 0x07, expectedID: 0x80)
        }
        #expect(throws: RazerError.unsupported(commandClass: 0x07, commandID: 0x80)) {
            try RazerReportCodec.decode(statusPacket(0x05), expectedClass: 0x07, expectedID: 0x80)
        }
    }

    @Test("电量档位按 5 / 15 / 90 划分")
    func batteryBands() {
        #expect(RazerReportCodec.level(percentage: 0) == .critical)
        #expect(RazerReportCodec.level(percentage: 5) == .critical)
        #expect(RazerReportCodec.level(percentage: 6) == .low)
        #expect(RazerReportCodec.level(percentage: 15) == .low)
        #expect(RazerReportCodec.level(percentage: 16) == .good)
        #expect(RazerReportCodec.level(percentage: 89) == .good)
        #expect(RazerReportCodec.level(percentage: 90) == .full)
        #expect(RazerReportCodec.level(percentage: 100) == .full)
    }

    @Test("构造样例的档位列表只解析，不包含写命令")
    func constructedStageList() {
        let arguments: [UInt8] = [
            0x01, 0x02, 0x02,
            0x01, 0x03, 0x20, 0x03, 0x20, 0x00, 0x00,
            0x02, 0x06, 0x40, 0x06, 0x40, 0x00, 0x00,
        ]
        let list = RazerReportCodec.dpiStages(arguments)
        #expect(list?.activeIndex == 2)
        #expect(list?.stages.map(\.x) == [800, 1600])
        #expect(list?.stages.map(\.index) == [1, 2])
    }
}

@Suite("M5 Razer transport and write gate")
struct M5GateTests {
    @Test("忙两次后成功；一直忙超过 5 次则失败")
    func busyRetries() throws {
        let request = RazerReportCodec.encode(
            transactionID: 0x1F, commandClass: 0x07, commandID: 0x80, dataSize: 0x02
        )
        var pauses = 0
        var attempts = 0
        let success = try RazerTransactor.transact(request: request, pause: { _ in pauses += 1 }) { _ in
            attempts += 1
            return attempts < 3 ? statusPacket(0x01) : statusPacket(0x02)
        }
        #expect(success[0] == 0x02)
        #expect(attempts == 3)
        #expect(pauses == 2)

        attempts = 0
        #expect(throws: RazerError.busy) {
            try RazerTransactor.transact(request: request, pause: { _ in }) { _ in
                attempts += 1
                return statusPacket(0x01)
            }
        }
        #expect(attempts == 5)
    }

    @Test("没有许可、VARSTORE、超范围、没读过当前值都会拒绝；条件齐了才放行")
    func writeGate() throws {
        let packet = setPacket(dpi: 1600, store: 0x00)
        #expect(throws: RazerError.writeNotPermitted) {
            try RazerWriteGate.authorize(packet: packet, permit: false, didReadCurrentDPI: true)
        }
        var stored = packet
        stored[8] = 0x01
        #expect(throws: RazerError.storeNotTemporary) {
            try RazerWriteGate.authorize(packet: stored, permit: true, didReadCurrentDPI: true)
        }
        #expect(throws: RazerError.dpiOutOfRange(value: 50, minimum: 100, maximum: 50_000)) {
            try RazerWriteGate.authorize(packet: setPacket(dpi: 50, store: 0x00), permit: true, didReadCurrentDPI: true)
        }
        #expect(throws: RazerError.dpiOutOfRange(value: 50_001, minimum: 100, maximum: 50_000)) {
            try RazerWriteGate.authorize(packet: setPacket(dpi: 50_001, store: 0x00), permit: true, didReadCurrentDPI: true)
        }
        #expect(throws: RazerError.dpiNotRead) {
            try RazerWriteGate.authorize(packet: packet, permit: true, didReadCurrentDPI: false)
        }
        try RazerWriteGate.authorize(packet: packet, permit: true, didReadCurrentDPI: true)
        try RazerWriteGate.authorize(packet: setPacket(dpi: 100, store: 0x00), permit: true, didReadCurrentDPI: true)
        try RazerWriteGate.authorize(packet: setPacket(dpi: 50_000, store: 0x00), permit: true, didReadCurrentDPI: true)
    }

    @Test("白名单外的命令在发送前被拒绝")
    func whitelistRejectsBeforeSend() throws {
        let transport = ScriptedRazerTransport()
        let driver = try RazerMouseDriver(transport: transport, productID: 0x00E6, pause: { _ in })
        let forbidden: [(UInt8, UInt8)] = [
            (0x04, 0x06),
            (0x00, 0x04),
            (0x00, 0x05),
            (0x00, 0x82),
            (0x03, 0x00),
            (0x03, 0x10),
        ]
        for command in forbidden {
            #expect(throws: RazerError.disallowedCommand(commandClass: command.0, commandID: command.1)) {
                _ = try driver.execute(
                    commandClass: command.0,
                    commandID: command.1,
                    dataSize: 0x02,
                    arguments: [],
                    writing: false
                )
            }
            #expect(throws: RazerError.disallowedCommand(commandClass: command.0, commandID: command.1)) {
                _ = try driver.execute(
                    commandClass: command.0,
                    commandID: command.1,
                    dataSize: 0x02,
                    arguments: [0x01],
                    writing: true
                )
            }
        }
        #expect(transport.sent.isEmpty)
    }

    @Test("dry-run 只发送一次 04/85，不发送 04/05")
    func dryRunReadsCurrentAndDoesNotWrite() throws {
        let transport = ScriptedRazerTransport()
        transport.enqueue([
            measuredResponse(
                commandClass: 0x04, commandID: 0x85, dataSize: 0x07,
                arguments: [0x00, 0x03, 0x20, 0x03, 0x20]
            ),
        ])
        let driver = try RazerMouseDriver(transport: transport, productID: 0x00E6, pause: { _ in })
        let result = try driver.previewSetDPI(1600, permit: true)
        #expect(transport.sent.count == 1)
        #expect(transport.sent[0][6] == 0x04)
        #expect(transport.sent[0][7] == 0x85)
        #expect(transport.sent.allSatisfy { $0[7] != 0x05 })
        #expect(result.dryRun)
        #expect(result.previousX == 800)
        #expect(result.readbackX == nil)
        #expect(Array(result.requestBytes[0..<8]) == [0x00, 0x1F, 0x00, 0x00, 0x00, 0x07, 0x04, 0x05])
        #expect(result.requestBytes[8] == 0x00)
        #expect(Array(result.requestBytes[9..<13]) == [0x06, 0x40, 0x06, 0x40])
        #expect(result.requestBytes[88] == 0x06)
        #expect(result.requestBytes.count == 90)
    }

    @Test("数据长度和 CRC 不对时写入门控拒绝")
    func writeGateRejectsBadSizeAndCRC() throws {
        var wrongSize = setPacket(dpi: 1600, store: 0x00)
        wrongSize[5] = 0x02
        wrongSize[88] = RazerReportCodec.crc(wrongSize)
        #expect(throws: RazerError.dataSizeMismatch(0x02)) {
            try RazerWriteGate.authorize(packet: wrongSize, permit: true, didReadCurrentDPI: true)
        }
        #expect(throws: RazerError.badLength(89)) {
            try RazerWriteGate.authorize(
                packet: Array(setPacket(dpi: 1600, store: 0x00).prefix(89)),
                permit: true,
                didReadCurrentDPI: true
            )
        }
        var badCRC = setPacket(dpi: 1600, store: 0x00)
        badCRC[88] ^= 0xFF
        #expect(throws: RazerError.badCRC) {
            try RazerWriteGate.authorize(packet: badCRC, permit: true, didReadCurrentDPI: true)
        }
    }

    @Test("X 和 Y 不同的 DPI 写入被拒绝")
    func writeGateRejectsDifferentAxes() throws {
        var packet = setPacket(dpi: 1600, store: 0x00)
        packet[11] = 0x03
        packet[12] = 0x20
        packet[88] = RazerReportCodec.crc(packet)
        #expect(throws: RazerError.dpiAxesDiffer) {
            try RazerWriteGate.authorize(packet: packet, permit: true, didReadCurrentDPI: true)
        }
    }

    @Test("白名单拒绝灯光 class 0x0F")
    func whitelistRejectsLightingClass() throws {
        let transport = ScriptedRazerTransport()
        let driver = try RazerMouseDriver(transport: transport, productID: 0x00E6, pause: { _ in })
        for commandID: UInt8 in [0x00, 0x02] {
            #expect(throws: RazerError.disallowedCommand(commandClass: 0x0F, commandID: commandID)) {
                _ = try driver.execute(
                    commandClass: 0x0F,
                    commandID: commandID,
                    dataSize: 0x02,
                    arguments: [],
                    writing: false
                )
            }
        }
        #expect(transport.sent.isEmpty)
    }

    @Test("正式写入会先读再发 NOSTORE；没许可或超范围时一次都不发")
    func setDPISendsOnlyATemporaryWrite() throws {
        let transport = ScriptedRazerTransport()
        let driver = try RazerMouseDriver(transport: transport, productID: 0x00E6, pause: { _ in })
        #expect(throws: RazerError.writeNotPermitted) {
            try driver.setDPI(1600, permit: false)
        }
        #expect(throws: RazerError.dpiOutOfRange(value: 99, minimum: 100, maximum: 50_000)) {
            try driver.setDPI(99, permit: true)
        }
        #expect(throws: RazerError.dpiOutOfRange(value: 70_000, minimum: 100, maximum: 50_000)) {
            try driver.setDPI(70_000, permit: true)
        }
        #expect(transport.sent.isEmpty)

        transport.enqueue([
            measuredResponse(commandClass: 0x04, commandID: 0x85, dataSize: 0x07, arguments: [0x00, 0x03, 0x20, 0x03, 0x20]),
            measuredResponse(commandClass: 0x04, commandID: 0x05, dataSize: 0x07, arguments: [0x00, 0x06, 0x40, 0x06, 0x40]),
            measuredResponse(commandClass: 0x04, commandID: 0x85, dataSize: 0x07, arguments: [0x00, 0x06, 0x40, 0x06, 0x40]),
        ])
        let written = try driver.setDPI(1600, permit: true)
        #expect(written.previousX == 800)
        #expect(written.readbackX == 1600)
        #expect(written.dryRun == false)
        #expect(transport.sent.count == 3)
        #expect(transport.sent[0][7] == 0x85)
        #expect(transport.sent[0][8] == 0x00)
        #expect(transport.sent[1][6] == 0x04)
        #expect(transport.sent[1][7] == 0x05)
        #expect(transport.sent[1][8] == 0x00)
        #expect(transport.sent[2][7] == 0x85)
    }
}

@Suite("M5 Razer identity, session, and CLI")
struct M5SessionTests {
    @Test("只匹配 0x00E6 的命令接口，设备 id 不含序列号")
    func identity() {
        #expect(RazerDeviceProfile.matchesCommandInterface(razerInfo(productID: 0x00E6, usagePage: 0x000C, usage: 0x0001)))
        #expect(!RazerDeviceProfile.matchesCommandInterface(razerInfo(productID: 0x00E6, usagePage: 0xFF13, usage: 0x0001)))
        #expect(!RazerDeviceProfile.matchesCommandInterface(razerInfo(productID: 0x00E5, usagePage: 0x000C, usage: 0x0001)))
        #expect(RazerDeviceProfile.transactionID(productID: 0x00E5) == nil)
        let id = RazerDeviceProfile.deviceID(locationID: 0x0102_0304, productID: 0x00E6)
        #expect(id == "razer:loc:01020304:00e6")
        #expect(!id.contains("SECRET"))
        #expect(MouseVendor.logitech.rawValue == "logitech")
        #expect(MouseVendor.razer.rawValue == "razer")
    }

    @Test("刷新读到真机样例；超时变成休眠；拔掉接收器后离线")
    func sessionSleepAndRemoval() async throws {
        let transport = ScriptedRazerTransport(queue: telemetryResponses(stages: .unsupported))
        let info = razerInfo(productID: 0x00E6, usagePage: 0x000C, usage: 0x0001)
        let hotplug = TestHotplug()
        let session = RazerDeviceSession(
            supply: FixedRazerSupply(device: RazerLiveDevice(info: info, transport: transport)),
            hotplug: hotplug,
            pause: { _ in }
        )
        defer { session.shutdown() }
        await session.start(polling: false)
        let online = await session.currentSnapshot()
        let device = try #require(online.devices.first)
        #expect(online.receiverPresent)
        #expect(device.link == .online)
        #expect(device.vendor == .razer)
        #expect(device.protocolVersion == "1.2")
        #expect(device.battery?.percentage == 93)
        #expect(device.battery?.charging == .discharging)
        #expect(device.dpi?.currentX == 800)
        #expect(device.dpi?.onboardMode == nil)
        #expect(device.dpiStages == nil)
        #expect(device.dpiControl == .slider)
        #expect(device.id == "razer:loc:0000002a:00e6")
        #expect(!device.id.contains("SECRET"))
        #expect(transport.sent.map { $0[6] } == [0x00, 0x07, 0x07, 0x04, 0x04])
        #expect(transport.sent.map { $0[7] } == [0x81, 0x80, 0x84, 0x85, 0x86])
        #expect(transport.sent[3][8] == 0x00)
        #expect(transport.sent[4][8] == 0x01)
        #expect(transport.sent.allSatisfy { $0[7] != 0x05 })

        let before = transport.sent.count
        transport.enqueue([statusPacket(0x04)])
        await session.pollOnce()
        let sleeping = await session.currentSnapshot()
        #expect(sleeping.devices.first?.link == .sleeping)
        #expect(sleeping.devices.first?.battery?.percentage == 93)
        #expect(transport.sent.count == before + 1)

        hotplug.simulateRemoval(device.id)
        let removed = await waitSnapshot(session) { $0.receiverPresent == false && $0.devices.first?.link == .offline }
        #expect(removed)
    }

    @Test("拔出回调读不到位置时不编造设备 ID")
    func removalKeyDoesNotInventAnID() {
        let opened = "razer:loc:00130000:00e6"
        #expect(
            RazerRemovalKey.resolve(locationID: nil, productID: nil, matchedOpenedID: opened)
                == .remove(opened)
        )
        #expect(RazerRemovalKey.resolve(locationID: nil, productID: 0x00E6, matchedOpenedID: nil) == .refresh)
        #expect(RazerRemovalKey.resolve(locationID: nil, productID: nil, matchedOpenedID: nil) == .refresh)
        let reliable = RazerDeviceProfile.deviceID(locationID: 0x0013_0000, productID: 0x00E6)
        #expect(
            RazerRemovalKey.resolve(locationID: 0x0013_0000, productID: 0x00E6, matchedOpenedID: nil)
                == .remove(reliable)
        )
        #expect(RazerDeviceProfile.deviceID(locationID: nil, productID: 0x00E6) == "razer:loc:00000000:00e6")
        #expect(reliable != "razer:loc:00000000:00e6")
    }

    @Test("打开之后拔出且回调 ID 对不上时，雷蛇离线并且组合列表不再包含它")
    func removalWithUnreadableLocationDropsRazer() async throws {
        let transport = ScriptedRazerTransport(queue: telemetryResponses(stages: .unsupported))
        let info = razerInfo(productID: 0x00E6, usagePage: 0x000C, usage: 0x0001)
        let supply = SwitchableRazerSupply(device: RazerLiveDevice(info: info, transport: transport))
        let hotplug = TestHotplug()
        let razerSession = RazerDeviceSession(supply: supply, hotplug: hotplug, pause: { _ in })
        let logitech = sampleDevice(id: "logi:test", vendor: .logitech)
        let logitechSession = QueueSession(snapshot: SessionSnapshot(devices: [logitech], receiverPresent: true))
        let composite = CompositeDeviceSession(children: [logitechSession, razerSession])
        defer { composite.shutdown() }
        await composite.start(polling: false)

        let online = await razerSession.currentSnapshot()
        let device = try #require(online.devices.first)
        #expect(online.receiverPresent)
        #expect(device.link == .online)
        let bogus = RazerDeviceProfile.deviceID(locationID: nil, productID: 0x00E6)
        #expect(bogus != device.id)
        let before = await composite.currentSnapshot()
        #expect(before.devices.map(\.id) == [logitech.id, device.id])

        supply.available = false
        hotplug.simulateRemoval(bogus)
        let removed = await waitSnapshot(razerSession) {
            $0.receiverPresent == false && $0.devices.allSatisfy { $0.link != .online }
        }
        #expect(removed)
        let after = await composite.currentSnapshot()
        #expect(after.devices.map(\.id) == [logitech.id])
        #expect(!after.devices.contains { $0.vendor == .razer })

        transport.enqueue(telemetryResponses(stages: .unsupported))
        supply.available = true
        hotplug.simulateInsertion()
        let restored = await waitSnapshot(razerSession) {
            $0.receiverPresent && $0.devices.first?.link == .online
        }
        #expect(restored)
        let back = await composite.currentSnapshot()
        #expect(back.devices.map(\.id) == [logitech.id, device.id])
    }

    @Test("两个厂商的快照合成一个列表，拔掉雷蛇后只剩罗技")
    func compositeDropsAnUnpluggedVendor() async {
        let logitech = TrackedDevice(
            id: "logi:test",
            devIdx: 1,
            receiverKey: "logi",
            modelName: "PRO X 2",
            manufacturer: "Logitech",
            connection: .receiver,
            link: .online,
            vendor: .logitech
        )
        let razer = TrackedDevice(
            id: "razer:loc:00000001:00e6",
            devIdx: 0,
            receiverKey: "razer:loc:00000001:00e6",
            modelName: "Razer Viper V4 Pro",
            manufacturer: "Razer",
            connection: .receiver,
            link: .online,
            vendor: .razer
        )
        let logitechSession = QueueSession(snapshot: SessionSnapshot(devices: [logitech], receiverPresent: true))
        let razerSession = QueueSession(snapshot: SessionSnapshot(devices: [razer], receiverPresent: true))
        let composite = CompositeDeviceSession(children: [logitechSession, razerSession])
        defer { composite.shutdown() }
        await composite.start(polling: false)
        let both = await composite.currentSnapshot()
        #expect(both.receiverPresent)
        #expect(both.devices.map(\.id) == [logitech.id, razer.id])
        razerSession.snapshot = SessionSnapshot(devices: [razer], receiverPresent: false)
        let remaining = await composite.currentSnapshot()
        #expect(remaining.receiverPresent)
        #expect(remaining.devices.map(\.id) == [logitech.id])
    }

    @Test("probe-razer 能解析；雷蛇设备拒绝罗技档位命令，退出码是 4")
    func commandLinePolicy() throws {
        #expect(try CLIParser.parse(["minamouse-cli", "probe-razer", "--json", "--verbose"])
            == .probeRazer(json: true, verbose: true))
        #expect(try CLIParser.parse(["minamouse-cli", "probe-razer"])
            == .probeRazer(json: false, verbose: false))
        try VendorCommandPolicy.assertSupportsDPIIndex(vendor: .logitech)
        #expect(throws: RazerError.unsupportedOperation("档位切换")) {
            try VendorCommandPolicy.assertSupportsDPIIndex(vendor: .razer)
        }
        #expect(CLIExitCode.code(for: RazerError.unsupportedOperation("档位切换")) == 4)
        #expect(CLIExitCode.code(for: RazerError.timeout) == 3)
        #expect(CLIExitCode.code(for: RazerError.dpiOutOfRange(value: 1, minimum: 100, maximum: 50_000)) == 5)
        #expect(CLIExitCode.code(for: RazerError.disallowedCommand(commandClass: 0x00, commandID: 0x82)) == 4)
        #expect(CLIExitCode.code(for: RazerError.dataSizeMismatch(0x02)) == 4)
    }

    @Test("首次读取遇到非超时错误时设备离线并保留错误")
    func newDeviceStaysOfflineWhenTheFirstReadFails() async throws {
        let transport = ScriptedRazerTransport(queue: [statusPacket(0x03)])
        let info = razerInfo(productID: 0x00E6, usagePage: 0x000C, usage: 0x0001)
        let session = RazerDeviceSession(
            supply: FixedRazerSupply(device: RazerLiveDevice(info: info, transport: transport)),
            hotplug: TestHotplug(),
            pause: { _ in }
        )
        defer { session.shutdown() }
        await session.start(polling: false)
        let snapshot = await session.currentSnapshot()
        let device = try #require(snapshot.devices.first)
        #expect(snapshot.receiverPresent)
        #expect(device.link == .offline)
        #expect(device.lastError != nil)
        #expect(device.protocolVersion == nil)
        #expect(device.dpi == nil)
    }

    @Test("第一帧合并快照同时包含两个子会话，refresh 并发执行")
    func compositePublishesBothDevicesOnTheFirstFrame() async {
        let logitech = sampleDevice(id: "logi:test", vendor: .logitech)
        let razer = sampleDevice(id: "razer:loc:00000001:00e6", vendor: .razer)
        let logitechSession = QueueSession(snapshot: SessionSnapshot(devices: [logitech], receiverPresent: true))
        let razerSession = QueueSession(
            snapshot: SessionSnapshot(devices: [razer], receiverPresent: true),
            startDelay: .milliseconds(80)
        )
        let composite = CompositeDeviceSession(children: [logitechSession, razerSession])
        defer { composite.shutdown() }
        let snapshots = composite.snapshots
        var iterator = snapshots.makeAsyncIterator()
        await composite.start(polling: false)
        let first = await iterator.next()
        #expect(first?.devices.map(\.id) == [logitech.id, razer.id])

        logitechSession.refreshDelay = .milliseconds(300)
        razerSession.refreshDelay = .milliseconds(300)
        let clock = ContinuousClock()
        let started = clock.now
        await composite.refresh()
        #expect(clock.now - started < .milliseconds(480))
    }

    @Test("组合会话把 setDPI 和 setDPIIndex 交给拥有该设备的子会话")
    func compositeRoutesWritesToTheOwningChild() async throws {
        let logitech = sampleDevice(id: "logi:test", vendor: .logitech)
        let razer = sampleDevice(id: "razer:loc:00000001:00e6", vendor: .razer)
        let logitechSession = QueueSession(snapshot: SessionSnapshot(devices: [logitech], receiverPresent: true))
        let razerSession = QueueSession(snapshot: SessionSnapshot(devices: [razer], receiverPresent: true))
        razerSession.indexError = RazerError.unsupportedOperation("档位切换")
        let composite = CompositeDeviceSession(children: [logitechSession, razerSession])
        defer { composite.shutdown() }

        let written = try await composite.setDPI(deviceID: razer.id, value: 1600)
        #expect(written.requested == 1600)
        #expect(razerSession.dpiCalls.count == 1)
        #expect(razerSession.dpiCalls.first?.deviceID == razer.id)
        #expect(razerSession.dpiCalls.first?.value == 1600)
        #expect(logitechSession.dpiCalls.isEmpty)

        await #expect(throws: RazerError.unsupportedOperation("档位切换")) {
            try await composite.setDPIIndex(deviceID: razer.id, index: 1)
        }
        #expect(razerSession.indexCalls.count == 1)
        #expect(razerSession.indexCalls.first?.deviceID == razer.id)
        #expect(razerSession.indexCalls.first?.value == 1)
        #expect(logitechSession.indexCalls.isEmpty)

        _ = try await composite.setDPIIndex(deviceID: logitech.id, index: 2)
        #expect(logitechSession.indexCalls.count == 1)
        #expect(logitechSession.indexCalls.first?.deviceID == logitech.id)
        #expect(logitechSession.indexCalls.first?.value == 2)
        #expect(razerSession.indexCalls.count == 1)
    }

    @Test("指定已超时的雷蛇时退出码是 3，雷蛇读回不一致时也是 7")
    func razerTimeoutAndReadbackExitCodes() throws {
        #expect(throws: CLICommandError.noResponse(
            "Device razer:loc:00130000:00e6 did not respond. The mouse may be asleep; move it and retry."
        )) {
            _ = try DeviceSelector.select(
                ids: ["logi:online"],
                requestedID: "razer:loc:00130000:00e6",
                sawTimeout: true,
                failureMessage: nil,
                timedOutIDs: ["razer:loc:00130000:00e6"]
            )
        }
        #expect(try DeviceSelector.select(
            ids: ["logi:online"],
            requestedID: "logi:online",
            sawTimeout: true,
            failureMessage: nil,
            timedOutIDs: ["razer:loc:00130000:00e6"]
        ) == 0)

        let mismatch = DPISetResult(
            previousX: 800, previousY: 800, requested: 1600,
            readbackX: 800, readbackY: 1600, dryRun: false, requestBytes: []
        )
        let yMismatch = DPISetResult(
            previousX: 800, previousY: 800, requested: 1600,
            readbackX: 1600, readbackY: 800, dryRun: false, requestBytes: []
        )
        let matched = DPISetResult(
            previousX: 800, previousY: 800, requested: 1600,
            readbackX: 1600, readbackY: 1600, dryRun: false, requestBytes: []
        )
        let dryRun = DPISetResult(
            previousX: 800, previousY: 800, requested: 1600,
            readbackX: nil, readbackY: nil, dryRun: true, requestBytes: [0x00]
        )
        #expect(CLIExitCode.code(for: mismatch, vendor: .razer) == 7)
        #expect(CLIExitCode.code(for: yMismatch, vendor: .razer) == 7)
        #expect(CLIExitCode.code(for: matched, vendor: .razer) == 0)
        #expect(CLIExitCode.code(for: dryRun, vendor: .razer) == 0)
        #expect(CLIExitCode.code(for: mismatch, vendor: .logitech) == 0)
        #expect(CLIParser.helpText.contains("exit code 7"))
        #expect(CLIParser.helpText.contains("The Logitech path does not use that check."))
    }

    @Test("probe-razer 的 JSON 在空、一台和多台时顶层结构相同")
    func probeJSONUsesOneObject() throws {
        let empty = RazerProbeEnvelope(
            devices: [],
            status: RazerProbeEnvelope.statusNotFound,
            message: "Razer Viper V4 Pro command interface: NOT FOUND",
            otherProductIDs: []
        )
        let openFailed = RazerProbeEnvelope(
            devices: [],
            status: RazerProbeEnvelope.statusOpenFailed,
            message: "open failed",
            openReturnName: "kIOReturnNotPermitted",
            openReturnCode: "0xE00002E2",
            otherProductIDs: ["0x00E5"]
        )
        let timeout = RazerProbeEnvelope(
            devices: [],
            status: RazerProbeEnvelope.statusTimeout,
            message: "asleep",
            otherProductIDs: []
        )
        let one = RazerProbeEnvelope(
            devices: [probeReading("razer:a")],
            status: RazerProbeEnvelope.statusOK,
            otherProductIDs: []
        )
        let many = RazerProbeEnvelope(
            devices: [probeReading("razer:a"), probeReading("razer:b")],
            status: RazerProbeEnvelope.statusOK,
            otherProductIDs: []
        )
        for envelope in [empty, openFailed, timeout, one, many] {
            let data = try JSONEncoder().encode(envelope)
            let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
            let devices = try #require(object["devices"] as? [Any])
            #expect(devices.count == envelope.devices.count)
            #expect(object["status"] as? String == envelope.status)
        }
        #expect(CLIParser.helpText.contains("\"devices\" array"))
    }
}

private func measuredResponse(
    commandClass: UInt8,
    commandID: UInt8,
    dataSize: UInt8,
    arguments: [UInt8]
) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 90)
    bytes[0] = 0x02
    bytes[1] = 0x1F
    bytes[5] = dataSize
    bytes[6] = commandClass
    bytes[7] = commandID
    for (offset, byte) in arguments.enumerated() where offset < 80 {
        bytes[8 + offset] = byte
    }
    bytes[88] = RazerReportCodec.crc(bytes)
    return bytes
}

private func statusPacket(_ status: UInt8) -> [UInt8] {
    var bytes = [UInt8](repeating: 0, count: 90)
    bytes[0] = status
    bytes[1] = 0x1F
    bytes[5] = 0x02
    bytes[6] = 0x07
    bytes[7] = 0x80
    bytes[88] = RazerReportCodec.crc(bytes)
    return bytes
}

private func setPacket(dpi: Int, store: UInt8) -> [UInt8] {
    var arguments = [UInt8](repeating: 0, count: 7)
    arguments[0] = store
    arguments[1] = UInt8((dpi >> 8) & 0xFF)
    arguments[2] = UInt8(dpi & 0xFF)
    arguments[3] = arguments[1]
    arguments[4] = arguments[2]
    return RazerReportCodec.encode(
        transactionID: 0x1F,
        commandClass: 0x04,
        commandID: 0x05,
        dataSize: 0x07,
        arguments: arguments
    )
}

private enum StageReply {
    case unsupported
}

private func telemetryResponses(stages: StageReply) -> [[UInt8]] {
    let stage: [UInt8]
    switch stages {
    case .unsupported:
        stage = statusPacket(0x05)
    }
    return [
        measuredResponse(commandClass: 0x00, commandID: 0x81, dataSize: 0x02, arguments: [0x01, 0x02]),
        measuredResponse(commandClass: 0x07, commandID: 0x80, dataSize: 0x02, arguments: [0x00, 0xEE]),
        measuredResponse(commandClass: 0x07, commandID: 0x84, dataSize: 0x02, arguments: [0x00, 0x00]),
        measuredResponse(commandClass: 0x04, commandID: 0x85, dataSize: 0x07, arguments: [0x00, 0x03, 0x20, 0x03, 0x20]),
        stage,
    ]
}

private func razerInfo(productID: UInt32, usagePage: UInt32, usage: UInt32) -> HIDInterfaceInfo {
    HIDInterfaceInfo(
        vendorID: 0x1532,
        productID: productID,
        manufacturer: "Razer",
        product: "Razer Viper V4 Pro",
        transport: "USB",
        locationID: 0x2A,
        primaryUsagePage: usagePage,
        primaryUsage: usage,
        deviceUsagePairs: [HIDUsagePair(usagePage: usagePage, usage: usage)],
        maxInputReportSize: 0,
        maxOutputReportSize: 0,
        maxFeatureReportSize: 90,
        serialNumber: "SECRET-SERIAL"
    )
}

private final class ScriptedRazerTransport: RazerReportTransport, @unchecked Sendable {
    private let lock = NSLock()
    private var queue: [[UInt8]]
    private var sentPackets: [[UInt8]] = []

    init(queue: [[UInt8]] = []) {
        self.queue = queue
    }

    var sent: [[UInt8]] {
        lock.lock()
        defer { lock.unlock() }
        return sentPackets
    }

    func enqueue(_ packets: [[UInt8]]) {
        lock.lock()
        queue.append(contentsOf: packets)
        lock.unlock()
    }

    func exchange(request: [UInt8], verboseLog: ((String) -> Void)?) throws -> [UInt8] {
        lock.lock()
        sentPackets.append(request)
        if queue.isEmpty {
            lock.unlock()
            throw RazerError.timeout
        }
        let next = queue.removeFirst()
        lock.unlock()
        return next
    }

    func close() {}
}

private final class FixedRazerSupply: RazerDeviceSupplying, @unchecked Sendable {
    let device: RazerLiveDevice
    init(device: RazerLiveDevice) { self.device = device }
    func openDevices(verboseLog: ((String) -> Void)?) -> [RazerLiveDevice] { [device] }
}

private final class SwitchableRazerSupply: RazerDeviceSupplying, @unchecked Sendable {
    let device: RazerLiveDevice
    private let lock = NSLock()
    private var storedAvailable = true

    init(device: RazerLiveDevice) {
        self.device = device
    }

    var available: Bool {
        get {
            lock.lock()
            defer { lock.unlock() }
            return storedAvailable
        }
        set {
            lock.lock()
            storedAvailable = newValue
            lock.unlock()
        }
    }

    func openDevices(verboseLog: ((String) -> Void)?) -> [RazerLiveDevice] {
        lock.lock()
        defer { lock.unlock() }
        return storedAvailable ? [device] : []
    }
}

private final class TestHotplug: HotplugListening, @unchecked Sendable {
    private let lock = NSLock()
    private var onInsert: (@Sendable () -> Void)?
    private var onRemove: (@Sendable (String?) -> Void)?

    func start(
        onInsert: @escaping @Sendable () -> Void,
        onRemove: @escaping @Sendable (String?) -> Void
    ) {
        lock.lock()
        self.onInsert = onInsert
        self.onRemove = onRemove
        lock.unlock()
    }

    func stop() {}

    func simulateInsertion() {
        lock.lock()
        let callback = onInsert
        lock.unlock()
        callback?()
    }

    func simulateRemoval(_ key: String?) {
        lock.lock()
        let callback = onRemove
        lock.unlock()
        callback?(key)
    }
}

private final class QueueSession: MouseDeviceSession, @unchecked Sendable {
    var snapshot: SessionSnapshot
    var startDelay: Duration
    var refreshDelay: Duration
    var indexError: Error?
    private let updates: AsyncStream<SessionSnapshot>
    private let continuation: AsyncStream<SessionSnapshot>.Continuation
    private let lock = NSLock()
    private var storedDPICalls: [WriteCall] = []
    private var storedIndexCalls: [WriteCall] = []

    init(snapshot: SessionSnapshot, startDelay: Duration = .zero) {
        self.snapshot = snapshot
        self.startDelay = startDelay
        self.refreshDelay = .zero
        let pair = AsyncStream<SessionSnapshot>.makeStream()
        updates = pair.stream
        continuation = pair.continuation
    }

    var dpiCalls: [WriteCall] {
        lock.lock()
        defer { lock.unlock() }
        return storedDPICalls
    }

    var indexCalls: [WriteCall] {
        lock.lock()
        defer { lock.unlock() }
        return storedIndexCalls
    }

    private func recordDPI(deviceID: String, value: Int) {
        lock.lock()
        storedDPICalls.append(WriteCall(deviceID: deviceID, value: value))
        lock.unlock()
    }

    private func recordIndex(deviceID: String, value: Int) -> Error? {
        lock.lock()
        storedIndexCalls.append(WriteCall(deviceID: deviceID, value: value))
        let error = indexError
        lock.unlock()
        return error
    }

    var snapshots: AsyncStream<SessionSnapshot> { updates }

    func start(polling: Bool) async {
        if startDelay > .zero {
            try? await Task.sleep(for: startDelay)
        }
        continuation.yield(snapshot)
    }

    func shutdown() { continuation.finish() }

    func refresh() async {
        if refreshDelay > .zero {
            try? await Task.sleep(for: refreshDelay)
        }
        continuation.yield(snapshot)
    }

    func pollOnce() async { continuation.yield(snapshot) }
    func currentSnapshot() async -> SessionSnapshot { snapshot }

    func setDPIIndex(deviceID: String, index: Int) async throws -> DPIIndexSetResult {
        if let error = recordIndex(deviceID: deviceID, value: index) { throw error }
        return DPIIndexSetResult(
            mode: .onboard,
            modeRaw: 0x01,
            previousIndex: 0,
            previousDPI: 800,
            previousDPIY: 800,
            requested: index,
            readbackIndex: UInt8(index),
            readbackDPI: 800,
            readbackDPIY: 800,
            dryRun: false,
            unchanged: false,
            requestBytes: []
        )
    }

    func setDPI(deviceID: String, value: Int) async throws -> DPISetResult {
        recordDPI(deviceID: deviceID, value: value)
        return DPISetResult(
            previousX: 800,
            previousY: 800,
            requested: value,
            readbackX: value,
            readbackY: value,
            dryRun: false,
            requestBytes: []
        )
    }
}

private struct WriteCall: Equatable {
    var deviceID: String
    var value: Int
}

private func sampleDevice(id: String, vendor: MouseVendor) -> TrackedDevice {
    TrackedDevice(
        id: id,
        devIdx: vendor == .razer ? 0 : 1,
        receiverKey: id,
        modelName: vendor == .razer ? "Razer Viper V4 Pro" : "PRO X 2",
        manufacturer: vendor == .razer ? "Razer" : "Logitech",
        connection: .receiver,
        link: .online,
        vendor: vendor
    )
}

private func probeReading(_ id: String) -> RazerProbeEnvelope.Reading {
    RazerProbeEnvelope.Reading(
        device: MouseDevice(id: id, vendor: .razer, modelName: "Razer Viper V4 Pro", connection: .receiver, online: true),
        firmware: "1.2",
        battery: RazerReportCodec.battery(raw: 238, chargingByte: 0, at: Date(timeIntervalSince1970: 0)),
        dpi: RazerReportCodec.dpiState(x: 800, y: 800),
        stages: nil,
        otherProductIDs: []
    )
}

private func waitSnapshot(
    _ session: RazerDeviceSession,
    _ body: (SessionSnapshot) -> Bool
) async -> Bool {
    for _ in 0..<50 {
        if body(await session.currentSnapshot()) { return true }
        try? await Task.sleep(for: .milliseconds(20))
    }
    return false
}
