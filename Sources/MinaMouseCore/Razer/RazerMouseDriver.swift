import Foundation

public final class RazerMouseDriver: @unchecked Sendable {
    private let transport: any RazerReportTransport
    private let transactionID: UInt8
    private let verboseLog: ((String) -> Void)?
    private let pause: @Sendable (Int) -> Void
    private var didReadCurrentDPI = false

    public init(
        transport: any RazerReportTransport,
        productID: UInt32,
        verboseLog: ((String) -> Void)? = nil,
        pause: @escaping @Sendable (Int) -> Void = { Thread.sleep(forTimeInterval: Double($0) / 1000) }
    ) throws {
        guard let transactionID = RazerDeviceProfile.transactionID(productID: productID) else {
            throw RazerError.unsupportedOperation("PID \(String(format: "0x%04X", productID))")
        }
        self.transport = transport
        self.transactionID = transactionID
        self.verboseLog = verboseLog
        self.pause = pause
    }

    public func readFirmware() throws -> String {
        let decoded = try execute(
            commandClass: 0x00,
            commandID: 0x81,
            dataSize: 0x02,
            arguments: [],
            writing: false
        )
        return RazerReportCodec.firmwareVersion(decoded.arguments)
    }

    public func readBattery(at date: Date = Date()) throws -> BatteryState {
        let level = try execute(
            commandClass: 0x07,
            commandID: 0x80,
            dataSize: 0x02,
            arguments: [],
            writing: false
        )
        let charging = try execute(
            commandClass: 0x07,
            commandID: 0x84,
            dataSize: 0x02,
            arguments: [],
            writing: false
        )
        let raw = level.arguments.count > 1 ? level.arguments[1] : 0
        let chargingByte = charging.arguments.count > 1 ? charging.arguments[1] : 0xFF
        return RazerReportCodec.battery(raw: raw, chargingByte: chargingByte, at: date)
    }

    public func readDPI() throws -> DPIState {
        let decoded = try execute(
            commandClass: 0x04,
            commandID: 0x85,
            dataSize: 0x07,
            arguments: [RazerDeviceProfile.noStore],
            writing: false
        )
        let axes = RazerReportCodec.dpi(arguments: decoded.arguments)
        didReadCurrentDPI = true
        return RazerReportCodec.dpiState(x: axes.x, y: axes.y)
    }

    /// Best-effort. `0x05` (unsupported) and `0x03` (failed) become nil so a mouse
    /// without a stage list still reports DPI. A timeout here is also nil: battery
    /// and DPI have already succeeded in the same refresh.
    public func readDPIStages() -> DPIStageList? {
        do {
            let decoded = try execute(
                commandClass: 0x04,
                commandID: 0x86,
                dataSize: 0x26,
                arguments: [RazerDeviceProfile.varStore],
                writing: false
            )
            return RazerReportCodec.dpiStages(decoded.arguments)
        } catch {
            return nil
        }
    }

    public func setDPI(_ value: Int, permit: Bool) throws -> DPISetResult {
        try applyDPI(value, dryRun: false, permit: permit)
    }

    public func previewSetDPI(_ value: Int, permit: Bool) throws -> DPISetResult {
        try applyDPI(value, dryRun: true, permit: permit)
    }

    func execute(
        commandClass: UInt8,
        commandID: UInt8,
        dataSize: UInt8,
        arguments: [UInt8],
        writing: Bool,
        permit: Bool = false
    ) throws -> RazerDecodedReport {
        let sent = try transmit(
            commandClass: commandClass,
            commandID: commandID,
            dataSize: dataSize,
            arguments: arguments,
            writing: writing,
            permit: permit,
            dryRun: false
        )
        guard let decoded = sent.decoded else {
            throw RazerError.transportFailure("Razer command produced no response")
        }
        return decoded
    }

    /// Whitelist, encode, and the write gate. `dryRun` skips the transport.
    private func transmit(
        commandClass: UInt8,
        commandID: UInt8,
        dataSize: UInt8,
        arguments: [UInt8],
        writing: Bool,
        permit: Bool,
        dryRun: Bool
    ) throws -> (packet: [UInt8], decoded: RazerDecodedReport?) {
        try RazerWhitelist.validate(commandClass: commandClass, commandID: commandID, writing: writing)
        let packet = RazerReportCodec.encode(
            transactionID: transactionID,
            commandClass: commandClass,
            commandID: commandID,
            dataSize: dataSize,
            arguments: arguments
        )
        if writing {
            try RazerWriteGate.authorize(packet: packet, permit: permit, didReadCurrentDPI: didReadCurrentDPI)
        }
        if dryRun {
            return (packet, nil)
        }
        let response = try RazerTransactor.transact(request: packet, pause: pause) { request in
            try transport.exchange(request: request, verboseLog: verboseLog)
        }
        let decoded = try RazerReportCodec.decode(response, expectedClass: commandClass, expectedID: commandID)
        return (packet, decoded)
    }

    private func applyDPI(_ value: Int, dryRun: Bool, permit: Bool) throws -> DPISetResult {
        guard permit else { throw RazerError.writeNotPermitted }
        try validateDPIValue(value)
        didReadCurrentDPI = false
        let current = try readDPI()
        return try finishSetDPI(value, current: current, dryRun: dryRun, permit: permit)
    }

    private func validateDPIValue(_ value: Int) throws {
        guard (RazerDeviceProfile.minimumDPI...RazerDeviceProfile.maximumDPI).contains(value) else {
            throw RazerError.dpiOutOfRange(
                value: value,
                minimum: RazerDeviceProfile.minimumDPI,
                maximum: RazerDeviceProfile.maximumDPI
            )
        }
    }

    private func finishSetDPI(_ value: Int, current: DPIState, dryRun: Bool, permit: Bool) throws -> DPISetResult {
        try validateDPIValue(value)
        var arguments = [UInt8](repeating: 0, count: 7)
        arguments[0] = RazerDeviceProfile.noStore
        arguments[1] = UInt8((value >> 8) & 0xFF)
        arguments[2] = UInt8(value & 0xFF)
        arguments[3] = arguments[1]
        arguments[4] = arguments[2]
        let sent = try transmit(
            commandClass: 0x04,
            commandID: 0x05,
            dataSize: 0x07,
            arguments: arguments,
            writing: true,
            permit: permit,
            dryRun: dryRun
        )
        if dryRun {
            return DPISetResult(
                previousX: current.currentX,
                previousY: current.currentY,
                requested: value,
                readbackX: nil,
                readbackY: nil,
                dryRun: true,
                requestBytes: sent.packet
            )
        }
        let after = try readDPI()
        return DPISetResult(
            previousX: current.currentX,
            previousY: current.currentY,
            requested: value,
            readbackX: after.currentX,
            readbackY: after.currentY,
            dryRun: false,
            requestBytes: sent.packet
        )
    }
}
