import Foundation

public struct SensorCapabilities: Codable, Sendable, Equatable {
    public let supportsYAxis: Bool
    public let supportsLOD: Bool
    public let flags: UInt8

    public init(supportsYAxis: Bool, supportsLOD: Bool, flags: UInt8) {
        self.supportsYAxis = supportsYAxis
        self.supportsLOD = supportsLOD
        self.flags = flags
    }
}

public struct SensorDPIReading: Codable, Sendable, Equatable {
    public let sensor: UInt8
    public let rawX: Int
    public let rawY: Int
    public let defaultX: Int
    public let defaultY: Int
    public let effectiveX: Int
    public let effectiveY: Int
    public let lod: UInt8

    public init(
        sensor: UInt8,
        rawX: Int,
        rawY: Int,
        defaultX: Int,
        defaultY: Int,
        effectiveX: Int,
        effectiveY: Int,
        lod: UInt8
    ) {
        self.sensor = sensor
        self.rawX = rawX
        self.rawY = rawY
        self.defaultX = defaultX
        self.defaultY = defaultY
        self.effectiveX = effectiveX
        self.effectiveY = effectiveY
        self.lod = lod
    }
}

public extension HIDPPCodec {
    static func decodeUnifiedBatteryStatus(payload: [UInt8], readAt: Date) throws -> BatteryState {
        guard payload.count >= 4 else {
            throw HIDPPError.malformedPacket("getStatus payload too short (\(payload.count) bytes)")
        }
        let discharge = payload[0]
        let levelBits = payload[1]
        let statusByte = payload[2]
        let external = payload[3]
        // 0 means the device did not report a percentage (Solaar falls back to the level).
        // Anything above 100 is not a percentage; keep the raw byte and treat it as unknown.
        let percentage: Int? = (discharge == 0 || discharge > 100) ? nil : Int(discharge)
        return BatteryState(
            percentage: percentage,
            percentageRaw: discharge,
            level: batteryLevel(fromBits: levelBits),
            levelBits: Int(levelBits),
            charging: chargingStatus(from: statusByte),
            externalPower: external != 0,
            externalPowerRaw: external,
            readAt: readAt
        )
    }

    /// `reply[2]` bit 0 is an independent Y axis, bit 1 is LOD.
    /// Solaar `ExtendedAdjustableDpi.validator_class.build`.
    static func decodeSensorCapabilities(payload: [UInt8]) throws -> SensorCapabilities {
        guard payload.count >= 3 else {
            throw HIDPPError.malformedPacket("getSensorCapabilities payload too short (\(payload.count) bytes)")
        }
        let flags = payload[2]
        return SensorCapabilities(
            supportsYAxis: (flags & 0x01) != 0,
            supportsLOD: (flags & 0x02) != 0,
            flags: flags
        )
    }

    /// Parameter bytes of fn5. A zero current value means "use the default"
    /// (Solaar `ExtendedAdjustableDpi.validate_read`).
    static func decodeSensorDPI(payload: [UInt8]) throws -> SensorDPIReading {
        guard payload.count >= 10 else {
            throw HIDPPError.malformedPacket("getSensorDpi payload too short (\(payload.count) bytes)")
        }
        let sensor = payload[0]
        let rawX = be16(payload, 1)
        let defaultX = be16(payload, 3)
        let rawY = be16(payload, 5)
        let defaultY = be16(payload, 7)
        return SensorDPIReading(
            sensor: sensor,
            rawX: rawX,
            rawY: rawY,
            defaultX: defaultX,
            defaultY: defaultY,
            effectiveX: rawX == 0 ? defaultX : rawX,
            effectiveY: rawY == 0 ? defaultY : rawY,
            lod: payload[9]
        )
    }

    /// Concatenate per-page payloads the way Solaar `produce_dpi_list` does:
    /// drop the echoed sensor/direction/page, then parse the byte stream.
    static func dpiListBytes(fromPagePayloads payloads: [[UInt8]]) -> [UInt8] {
        var bytes: [UInt8] = []
        for payload in payloads {
            if payload.count > 3 {
                bytes.append(contentsOf: payload.dropFirst(3))
            }
        }
        return bytes
    }

    /// True when a 2-byte-aligned `0x0000` appears anywhere in the concatenated DPI list.
    /// A pair of `0x00` bytes that straddles a uint16 boundary is not a terminator.
    /// Solaar checks only the suffix; that mis-fires when a page length is odd.
    static func dpiListHasAlignedTerminator(_ bytes: [UInt8]) -> Bool {
        var index = 0
        while index + 1 < bytes.count {
            if bytes[index] == 0 && bytes[index + 1] == 0 {
                return true
            }
            index += 2
        }
        return false
    }

    /// Logitech DPI list, Solaar `produce_dpi_list` chained layout.
    /// Big-endian uint16 values. `0x0000` ends the list. A value whose top 3 bits
    /// are `0b111` is a step (`value & 0x1FFF`); the previous value is the start
    /// and the next uint16 is the inclusive end, which then stays as the next start.
    /// A number that is not consumed as a range start is a discrete point.
    /// Rejects a leading step, `step == 0`, an end that is itself a step marker,
    /// a truncated end, `end <= start`, and a later value that overlaps or goes backwards.
    static func decodeDPIList(_ bytes: [UInt8]) throws -> [DPIRangeSegment] {
        var segments: [DPIRangeSegment] = []
        var index = 0
        var pending: Int?
        var pendingIsRangeEnd = false
        var previousEnd: Int?

        while index + 1 < bytes.count {
            let value = be16(bytes, index)
            if value == 0 {
                break
            }
            if isStepMarker(value) {
                guard let start = pending else {
                    throw HIDPPError.malformedPacket("DPI step marker without a preceding value")
                }
                let step = value & 0x1FFF
                guard step > 0 else {
                    throw HIDPPError.malformedPacket("DPI step is zero")
                }
                guard index + 3 < bytes.count else {
                    throw HIDPPError.malformedPacket("DPI range is truncated after the step marker")
                }
                let end = be16(bytes, index + 2)
                guard !isStepMarker(end) else {
                    throw HIDPPError.malformedPacket("DPI range end \(end) is a step marker")
                }
                guard end > start else {
                    throw HIDPPError.malformedPacket(
                        "Invalid DPI range start \(start) step \(step) end \(end)"
                    )
                }
                segments.append(DPIRangeSegment(start: start, end: end, step: step))
                previousEnd = end
                pending = end
                pendingIsRangeEnd = true
                index += 4
                continue
            }

            if let previous = pending, !pendingIsRangeEnd {
                guard value > previous else {
                    throw HIDPPError.malformedPacket(
                        "DPI list goes backwards or overlaps: \(value) is not above \(previous)"
                    )
                }
                segments.append(DPIRangeSegment(start: previous, end: previous, step: 0))
                previousEnd = previous
            } else if let previousEnd, value <= previousEnd {
                throw HIDPPError.malformedPacket(
                    "DPI list goes backwards or overlaps: \(value) is not above \(previousEnd)"
                )
            }
            pending = value
            pendingIsRangeEnd = false
            index += 2
        }

        if let pending, !pendingIsRangeEnd {
            segments.append(DPIRangeSegment(start: pending, end: pending, step: 0))
        }
        return segments
    }

    static func classifyDPI(value: Int, segments: [DPIRangeSegment]) -> DPIFit {
        var insideStep: (step: Int, start: Int)?
        for segment in segments {
            if segment.step == 0 {
                if value == segment.start {
                    return .fits
                }
                continue
            }
            if value >= segment.start && value <= segment.end {
                if (value - segment.start) % segment.step == 0 {
                    return .fits
                }
                if insideStep == nil {
                    insideStep = (segment.step, segment.start)
                }
            }
        }
        if let insideStep {
            return .misaligned(step: insideStep.step, start: insideStep.start)
        }
        return .outOfRange
    }

    static func decodeOnboardMode(payload: [UInt8]) throws -> (raw: UInt8, mode: OnboardMode) {
        guard let raw = payload.first else {
            throw HIDPPError.malformedPacket("getOnboardMode payload is empty")
        }
        let mode: OnboardMode
        switch raw {
        case 0x01: mode = .onboard
        case 0x02: mode = .host
        default: mode = .other
        }
        return (raw, mode)
    }

    static func batteryLevel(fromBits bits: UInt8) -> BatteryLevel {
        if (bits & 0x01) != 0 { return .critical }
        if (bits & 0x02) != 0 { return .low }
        if (bits & 0x04) != 0 { return .good }
        if (bits & 0x08) != 0 { return .full }
        return .unknown
    }

    static func chargingStatus(from byte: UInt8) -> ChargingStatus {
        switch byte {
        case 0: return .discharging
        case 1: return .charging
        case 2: return .almostFull
        case 3: return .full
        case 4: return .slowCharging
        case 5: return .batteryError
        case 6: return .overheating
        default: return .unknown
        }
    }

    private static func be16(_ bytes: [UInt8], _ offset: Int) -> Int {
        (Int(bytes[offset]) << 8) | Int(bytes[offset + 1])
    }

    private static func isStepMarker(_ value: Int) -> Bool {
        (value >> 13) == 0b111
    }
}

public enum DPIFit: Equatable, Sendable {
    case fits
    case outOfRange
    case misaligned(step: Int, start: Int)
}
