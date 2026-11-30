import Foundation

public final class LogitechMouseDriver: MouseControlling {
    public let device: MouseDevice
    public let devIdx: UInt8
    private let client: HIDPPClient
    private let swid: UInt8
    private let sensor: UInt8 = 0

    public init(
        client: HIDPPClient,
        devIdx: UInt8,
        device: MouseDevice,
        swid: UInt8 = HIDPPCodec.defaultSWID
    ) {
        self.client = client
        self.devIdx = devIdx
        self.device = device
        self.swid = swid
    }

    public func readBattery() throws -> BatteryState {
        try readBattery(at: Date())
    }

    public func readBattery(at date: Date) throws -> BatteryState {
        let featIdx = try requireFeature(0x1004)
        let payload = try send(
            featIdx: featIdx,
            featureID: 0x1004,
            function: 1,
            params: (0, 0, 0)
        )
        return try HIDPPCodec.decodeUnifiedBatteryStatus(payload: payload, readAt: date)
    }

    public func readDPI() throws -> DPIState {
        let featIdx = try requireFeature(0x2202)
        let capsPayload = try send(
            featIdx: featIdx,
            featureID: 0x2202,
            function: 1,
            params: (sensor, 0, 0)
        )
        let caps = try HIDPPCodec.decodeSensorCapabilities(payload: capsPayload)
        let rangesX = try readRanges(featIdx: featIdx, direction: 0)
        let rangesY = caps.supportsYAxis ? try readRanges(featIdx: featIdx, direction: 1) : []
        let reading = try readSensorDPI(featIdx: featIdx)

        var onboardMode: OnboardMode?
        var onboardRaw: UInt8?
        if let onboardIdx = try optionalFeature(0x8100) {
            let modePayload = try send(
                featIdx: onboardIdx,
                featureID: 0x8100,
                function: 2,
                params: (0, 0, 0)
            )
            let decoded = try HIDPPCodec.decodeOnboardMode(payload: modePayload)
            onboardMode = decoded.mode
            onboardRaw = decoded.raw
        }

        return DPIState(
            currentX: reading.effectiveX,
            currentY: caps.supportsYAxis ? reading.effectiveY : nil,
            defaultX: reading.defaultX,
            defaultY: caps.supportsYAxis ? reading.defaultY : nil,
            rangesX: rangesX,
            rangesY: rangesY,
            lod: caps.supportsLOD ? Int(reading.lod) : nil,
            supportsYAxis: caps.supportsYAxis,
            supportsLOD: caps.supportsLOD,
            onboardMode: onboardMode,
            onboardModeRaw: onboardRaw
        )
    }

    public func setDPI(_ value: Int) throws -> DPISetResult {
        try applyDPI(value, dryRun: false)
    }

    public func previewSetDPI(_ value: Int) throws -> DPISetResult {
        try applyDPI(value, dryRun: true)
    }

    private func applyDPI(_ value: Int, dryRun: Bool) throws -> DPISetResult {
        guard value > 0, value <= 0xFFFF else {
            throw HIDPPError.dpiOutOfRange(value: value, direction: 0)
        }
        let before = try readDPI()
        guard let featIdx = client.resolvedFeatureIndex(devIdx: devIdx, featureID: 0x2202) else {
            throw HIDPPError.featureIndexMismatch(
                featureID: 0x2202,
                expectedFeatIdx: nil,
                actualFeatIdx: 0,
                reason: "EXTENDED_ADJUSTABLE_DPI index was not resolved"
            )
        }
        let dpi = UInt16(value)
        let dpiY: UInt16 = before.supportsYAxis ? dpi : 0
        let lod = UInt8(clamping: before.lod ?? 0)
        let request = HIDPPRequest(
            devIdx: devIdx,
            featIdx: featIdx,
            featureID: 0x2202,
            function: 6,
            swid: swid,
            parameters: [
                sensor,
                UInt8(dpi >> 8), UInt8(dpi & 0xFF),
                UInt8(dpiY >> 8), UInt8(dpiY & 0xFF),
                lod,
            ]
        )
        if dryRun {
            try client.validateOutgoing(request, writePermit: .dpiSet)
            let bytes = try HIDPPCodec.encodeLongRequest(request)
            return DPISetResult(
                previousX: before.currentX,
                previousY: before.currentY,
                requested: value,
                readbackX: nil,
                readbackY: nil,
                dryRun: true,
                requestBytes: bytes
            )
        }
        do {
            _ = try client.sendRequest(request, writePermit: .dpiSet)
        } catch let error as HIDPPError {
            if case let .hidpp20Error(code, name) = error {
                throw HIDPPError.deviceRejectedWrite(
                    code: code,
                    name: name,
                    onboardMode: before.onboardMode,
                    onboardModeRaw: before.onboardModeRaw,
                    suggestHostMode: true
                )
            }
            throw error
        }
        let after = try readSensorDPI(featIdx: featIdx)
        let bytes = try HIDPPCodec.encodeLongRequest(request)
        return DPISetResult(
            previousX: before.currentX,
            previousY: before.currentY,
            requested: value,
            readbackX: after.effectiveX,
            readbackY: before.supportsYAxis ? after.effectiveY : nil,
            dryRun: false,
            requestBytes: bytes
        )
    }

    public func readDPIIndex() throws -> DPIIndexState {
        let onboardFeat = try requireFeature(0x8100)
        let dpiFeat = try requireFeature(0x2202)
        let snapshot = try readDPIIndexSnapshot(onboardFeat: onboardFeat, dpiFeat: dpiFeat)
        return DPIIndexState(
            mode: snapshot.mode,
            modeRaw: snapshot.modeRaw,
            index: snapshot.index,
            dpi: snapshot.dpiX,
            dpiY: snapshot.dpiY
        )
    }

    public func setDPIIndex(_ index: Int) throws -> DPIIndexSetResult {
        try applyDPIIndex(index, dryRun: false)
    }

    public func previewSetDPIIndex(_ index: Int) throws -> DPIIndexSetResult {
        try applyDPIIndex(index, dryRun: true)
    }

    /// Reads fn2, fn11, and `0x2202` fn5, then sends `0x8100` fn12 when the
    /// client gate allows it. The feature indexes come from IRoot.getFeature.
    private func applyDPIIndex(_ index: Int, dryRun: Bool) throws -> DPIIndexSetResult {
        guard (0...4).contains(index) else {
            throw HIDPPError.dpiIndexOutOfRange(index: index)
        }
        let onboardFeat = try requireFeature(0x8100)
        let dpiFeat = try requireFeature(0x2202)
        let before = try readDPIIndexSnapshot(onboardFeat: onboardFeat, dpiFeat: dpiFeat)
        let request = HIDPPRequest(
            devIdx: devIdx,
            featIdx: onboardFeat,
            featureID: 0x8100,
            function: 12,
            swid: swid,
            parameters: [UInt8(index)]
        )
        do {
            if dryRun {
                try client.validateOutgoing(request, writePermit: .dpiIndexSet)
                let bytes = try HIDPPCodec.encodeShortRequest(request)
                return dpiIndexResult(before, requested: index, after: nil, dryRun: true, unchanged: false, requestBytes: bytes)
            }
            _ = try client.sendRequest(request, writePermit: .dpiIndexSet)
        } catch let error as HIDPPError {
            if case .dpiIndexUnchanged = error {
                return dpiIndexResult(before, requested: index, after: nil, dryRun: dryRun, unchanged: true, requestBytes: [])
            }
            if case let .hidpp20Error(code, name) = error {
                throw HIDPPError.deviceRejectedWrite(
                    code: code,
                    name: name,
                    onboardMode: before.mode,
                    onboardModeRaw: before.modeRaw,
                    suggestHostMode: false
                )
            }
            throw error
        }
        let afterIndex = try HIDPPCodec.decodeCurrentDpiIndex(
            payload: try send(featIdx: onboardFeat, featureID: 0x8100, function: 11, params: (0, 0, 0))
        )
        let afterDPI = try readSensorDPI(featIdx: dpiFeat)
        let bytes = try HIDPPCodec.encodeShortRequest(request)
        return dpiIndexResult(
            before,
            requested: index,
            after: (afterIndex, afterDPI.effectiveX, afterDPI.effectiveY),
            dryRun: false,
            unchanged: false,
            requestBytes: bytes
        )
    }

    private func readDPIIndexSnapshot(
        onboardFeat: UInt8,
        dpiFeat: UInt8
    ) throws -> (modeRaw: UInt8, mode: OnboardMode, index: UInt8, dpiX: Int, dpiY: Int) {
        let mode = try HIDPPCodec.decodeOnboardMode(
            payload: try send(featIdx: onboardFeat, featureID: 0x8100, function: 2, params: (0, 0, 0))
        )
        let index = try HIDPPCodec.decodeCurrentDpiIndex(
            payload: try send(featIdx: onboardFeat, featureID: 0x8100, function: 11, params: (0, 0, 0))
        )
        let dpi = try readSensorDPI(featIdx: dpiFeat)
        return (mode.raw, mode.mode, index, dpi.effectiveX, dpi.effectiveY)
    }

    private func dpiIndexResult(
        _ before: (modeRaw: UInt8, mode: OnboardMode, index: UInt8, dpiX: Int, dpiY: Int),
        requested: Int,
        after: (index: UInt8, dpiX: Int, dpiY: Int)?,
        dryRun: Bool,
        unchanged: Bool,
        requestBytes: [UInt8]
    ) -> DPIIndexSetResult {
        DPIIndexSetResult(
            mode: before.mode,
            modeRaw: before.modeRaw,
            previousIndex: before.index,
            previousDPI: before.dpiX,
            previousDPIY: before.dpiY,
            requested: requested,
            readbackIndex: after?.index,
            readbackDPI: after?.dpiX,
            readbackDPIY: after?.dpiY,
            dryRun: dryRun,
            unchanged: unchanged,
            requestBytes: requestBytes
        )
    }

    private func readSensorDPI(featIdx: UInt8) throws -> SensorDPIReading {
        let dpiPayload = try send(
            featIdx: featIdx,
            featureID: 0x2202,
            function: 5,
            params: (sensor, 0, 0)
        )
        let reading = try HIDPPCodec.decodeSensorDPI(payload: dpiPayload)
        guard reading.sensor == sensor else {
            throw HIDPPError.dpiCurrentNotRead(devIdx: devIdx, sensor: sensor)
        }
        return reading
    }

    private func readRanges(featIdx: UInt8, direction: UInt8) throws -> [DPIRangeSegment] {
        for page in UInt8(0)..<8 {
            _ = try send(
                featIdx: featIdx,
                featureID: 0x2202,
                function: 2,
                params: (sensor, direction, page)
            )
            if let segments = client.storedDPISegments(devIdx: devIdx, sensor: sensor, direction: direction) {
                return segments
            }
        }
        throw HIDPPError.malformedPacket(
            "DPI range list for direction \(direction) did not terminate within 8 pages"
        )
    }

    private func requireFeature(_ featureID: UInt16) throws -> UInt8 {
        guard let index = try optionalFeature(featureID) else {
            throw HIDPPError.featureUnsupported(featureID: featureID)
        }
        return index
    }

    private func optionalFeature(_ featureID: UInt16) throws -> UInt8? {
        let payload = try send(
            featIdx: 0x00,
            featureID: 0x0000,
            function: 0,
            params: (UInt8((featureID >> 8) & 0xFF), UInt8(featureID & 0xFF), 0)
        )
        let decoded = try HIDPPCodec.decodeGetFeature(payload: payload)
        if decoded.featureIndex == 0 {
            return nil
        }
        return decoded.featureIndex
    }

    public func readOnboard() throws -> OnboardConfiguration {
        let featIdx = try requireFeature(0x8100)
        let info = try HIDPPCodec.decodeOnboardProfilesInfo(
            payload: try send(featIdx: featIdx, featureID: 0x8100, function: 0, params: (0, 0, 0))
        )
        let mode = try HIDPPCodec.decodeOnboardMode(
            payload: try send(featIdx: featIdx, featureID: 0x8100, function: 2, params: (0, 0, 0))
        )
        let current = try HIDPPCodec.decodeCurrentProfile(
            payload: try send(featIdx: featIdx, featureID: 0x8100, function: 4, params: (0, 0, 0))
        )
        let dpiIndex = try HIDPPCodec.decodeCurrentDpiIndex(
            payload: try send(featIdx: featIdx, featureID: 0x8100, function: 11, params: (0, 0, 0))
        )

        var sectors: [OnboardSectorRecord] = []
        var directory: [OnboardDirectoryEntry] = []
        var profiles: [OnboardProfileReading] = []
        var stop: OnboardReadStop?
        var note: String?
        var directoryTrusted = false
        var directoryFollowed = false
        var readsCompleted = 0
        var sectorErrors: [String] = []

        if info.memoryModelID != OnboardMemory.g402Model {
            note = "Memory model \(HexFormat.hex8(info.memoryModelID)) is not the G402 model (0x01); no sector was read."
        } else if info.sectorSize < 16 {
            note = "Sector size \(info.sectorSize) is below 16 bytes; no sector was read."
        } else {
            var gate = OnboardMemoryGate(
                allowedSectors: [OnboardMemory.userDirectorySector],
                sectorSize: info.sectorSize
            )
            let directoryRead = try readSector(
                OnboardMemory.userDirectorySector,
                sectorSize: info.sectorSize,
                featIdx: featIdx,
                gate: &gate
            )
            sectors.append(directoryRead.record)
            stop = directoryRead.stop
            if let deviceError = directoryRead.deviceError {
                sectorErrors.append("sector \(HexFormat.hex16(OnboardMemory.userDirectorySector)): \(deviceError)")
            }
            if directoryRead.record.data.count >= 4 {
                directory = HIDPPCodec.decodeProfileDirectory(
                    data: directoryRead.record.data,
                    profileCount: info.profileCount
                )
            }
            let directoryConflicts = !directoryRead.record.conflictOffsets.isEmpty
            directoryTrusted = directoryRead.record.crcMatches == true && !directoryConflicts
            let crcMismatch = directoryRead.record.crcMatches == false
            directoryFollowed = !directory.isEmpty && !crcMismatch && !directoryConflicts && stop == nil
            if directoryFollowed {
                if !directoryTrusted {
                    note = "Directory CRC was not checked. Entries in the readable prefix were followed. ROM profile sectors were not read (libratbag uses HIDPP20_ROM_PROFILES_G402 + i + 1, from 0x0101; Solaar rereads 0x0100 as a directory)."
                }
                let interpretation = OnboardProfileIndexInterpretation.interpret(
                    unknown: current.unknown,
                    rawIndex: current.profileIndex,
                    directory: directory
                )
                let order = OnboardProfileIndexInterpretation.readOrder(
                    directory: directory,
                    interpretation: interpretation
                )
                var attempted: Set<UInt16> = []
                var skipped: [String] = []
                for index in order {
                    if stop != nil { break }
                    let entry = directory[index]
                    if entry.sector == OnboardMemory.userDirectorySector
                        || Int(entry.sector) >= info.sectorCount
                    {
                        skipped.append(
                            "directory entry \(entry.index) sector \(HexFormat.hex16(entry.sector)) was not read because it is 0x0000 or not below sector count \(info.sectorCount)"
                        )
                        continue
                    }
                    if attempted.contains(entry.sector) {
                        continue
                    }
                    attempted.insert(entry.sector)
                    gate.allow(entry.sector)
                    let profileRead = try readSector(
                        entry.sector,
                        sectorSize: info.sectorSize,
                        featIdx: featIdx,
                        gate: &gate
                    )
                    if let deviceError = profileRead.deviceError {
                        sectorErrors.append("sector \(HexFormat.hex16(entry.sector)): \(deviceError)")
                    }
                    if !profileRead.record.data.isEmpty {
                        sectors.append(profileRead.record)
                    }
                    stop = profileRead.stop
                    guard info.profileFormatSupported, profileRead.record.data.count >= 13 else { continue }
                    let dpi = try HIDPPCodec.decodeOnboardProfileDPI(data: profileRead.record.data)
                    profiles.append(
                        OnboardProfileReading(
                            directoryIndex: entry.index,
                            sector: entry.sector,
                            enabled: entry.enabled,
                            reportRateRaw: dpi.reportRateRaw,
                            defaultSlot: dpi.defaultSlot,
                            shiftSlot: dpi.shiftSlot,
                            slots: dpi.slots,
                            crcMatches: profileRead.record.crcMatches
                        )
                    )
                }
                if !skipped.isEmpty {
                    let text = skipped.joined(separator: "; ")
                    note = note.map { $0 + " " + text } ?? text
                }
            } else if stop == nil && directoryConflicts {
                note = "User directory sector 0x0000 has conflicting bytes, so its CRC is not trusted and no profile sector was read. libratbag falls back to ROM profile sectors at HIDPP20_ROM_PROFILES_G402 + i + 1 (from 0x0101). Solaar rereads 0x0100 as another directory. Those addresses were not read."
            } else if stop == nil && crcMismatch {
                note = "User directory sector 0x0000 CRC did not match, so no profile sector was read. libratbag falls back to ROM profile sectors at HIDPP20_ROM_PROFILES_G402 + i + 1 (from 0x0101). Solaar rereads 0x0100 as another directory. Those addresses were not read."
            } else if stop == nil && directory.isEmpty {
                note = "The readable directory prefix has no profile entries, so no profile sector was read."
            }
            if !info.profileFormatSupported {
                let formatNote = "Profile format \(HexFormat.hex8(info.profileFormatID)) is outside the layouts libratbag parses, so DPI slots were not decoded."
                note = note.map { $0 + " " + formatNote } ?? formatNote
            }
            readsCompleted = gate.completedReads
        }

        if !sectorErrors.isEmpty {
            let joined = sectorErrors.joined(separator: "; ")
            note = note.map { $0 + " " + joined } ?? joined
        }
        let interpretation = OnboardProfileIndexInterpretation.interpret(
            unknown: current.unknown,
            rawIndex: current.profileIndex,
            directory: directory
        )
        let hits = HIDPPCodec.dpiHits(
            values: [800, 1600],
            profiles: profiles,
            currentEntry: interpretation.matchedEntry,
            currentDPIIndex: dpiIndex
        )
        let byteHits = HIDPPCodec.bytePatternHits(values: [800, 1600], sectors: sectors)
        return OnboardConfiguration(
            info: info,
            mode: mode.mode,
            modeRaw: mode.raw,
            currentProfile: current,
            profileIndex: interpretation,
            currentDPIIndex: dpiIndex,
            directory: directory,
            directoryTrusted: directoryTrusted,
            directoryFollowed: directoryFollowed,
            sectors: sectors,
            profiles: profiles,
            dpiHits: hits,
            byteHits: byteHits,
            readsCompleted: readsCompleted,
            readStop: stop,
            note: note
        )
    }

    private func readSector(
        _ sector: UInt16,
        sectorSize: Int,
        featIdx: UInt8,
        gate: inout OnboardMemoryGate
    ) throws -> (record: OnboardSectorRecord, stop: OnboardReadStop?, deviceError: String?) {
        var chunks: [(offset: Int, bytes: [UInt8])] = []
        for offset in OnboardMemoryGate.readOffsets(sectorSize: sectorSize) {
            do {
                try gate.authorize(sector: sector, offset: offset)
            } catch let error as HIDPPError {
                if case let .onboardReadBudgetExceeded(completed, rejectedSector, rejectedOffset) = error {
                    return (
                        OnboardSectorRecord.assemble(sector: sector, sectorSize: sectorSize, chunks: chunks),
                        OnboardReadStop(completedReads: completed, sector: rejectedSector, offset: rejectedOffset),
                        nil
                    )
                }
                throw error
            }
            let payload: [UInt8]
            do {
                payload = try sendParameters(
                    featIdx: featIdx,
                    featureID: 0x8100,
                    function: 5,
                    parameters: [
                        UInt8(sector >> 8),
                        UInt8(sector & 0xFF),
                        UInt8((offset >> 8) & 0xFF),
                        UInt8(offset & 0xFF),
                    ]
                )
            } catch let error as HIDPPError {
                switch error {
                case .hidpp10Error, .hidpp20Error:
                    return (
                        OnboardSectorRecord.assemble(sector: sector, sectorSize: sectorSize, chunks: chunks),
                        nil,
                        error.localizedDescription
                    )
                default:
                    throw error
                }
            }
            guard payload.count >= 16 else {
                throw HIDPPError.malformedPacket(
                    "memoryRead sector \(HexFormat.hex16(sector)) offset \(offset) returned \(payload.count) bytes"
                )
            }
            let count = min(16, max(0, sectorSize - offset))
            chunks.append((offset, Array(payload.prefix(count))))
        }
        return (OnboardSectorRecord.assemble(sector: sector, sectorSize: sectorSize, chunks: chunks), nil, nil)
    }

    private func send(
        featIdx: UInt8,
        featureID: UInt16,
        function: UInt8,
        params: (UInt8, UInt8, UInt8)
    ) throws -> [UInt8] {
        try client.sendRequest(
            HIDPPRequest(
                devIdx: devIdx,
                featIdx: featIdx,
                featureID: featureID,
                function: function,
                swid: swid,
                params: params
            )
        )
    }

    private func sendParameters(
        featIdx: UInt8,
        featureID: UInt16,
        function: UInt8,
        parameters: [UInt8]
    ) throws -> [UInt8] {
        try client.sendRequest(
            HIDPPRequest(
                devIdx: devIdx,
                featIdx: featIdx,
                featureID: featureID,
                function: function,
                swid: swid,
                parameters: parameters
            )
        )
    }
}

public enum DevIdxProbeOutcome: Equatable, Sendable {
    case online(MouseDevice)
    case timeout
    case absent
    case failed(String)
}

public enum SlotProbe: Equatable, Sendable {
    case online(MouseDevice, protocolVersion: String)
    case sleeping
    case offline
    case absent
    case failed(String)
}

public struct DiscoveredLogitechDevice {
    public let device: MouseDevice
    public let devIdx: UInt8
    public let client: HIDPPClient
    public let interfaceInfo: HIDInterfaceInfo

    public init(
        device: MouseDevice,
        devIdx: UInt8,
        client: HIDPPClient,
        interfaceInfo: HIDInterfaceInfo
    ) {
        self.device = device
        self.devIdx = devIdx
        self.client = client
        self.interfaceInfo = interfaceInfo
    }
}

public struct LogitechDiscoveryReport {
    public let devices: [DiscoveredLogitechDevice]
    public let sawTimeout: Bool
    public let failures: [String]

    public init(devices: [DiscoveredLogitechDevice], sawTimeout: Bool, failures: [String] = []) {
        self.devices = devices
        self.sawTimeout = sawTimeout
        self.failures = failures
    }
}

public enum LogitechDeviceDiscovery {
    /// Wireless slots first, then the wired device index.
    public static let probeIndices: [UInt8] = [0x01, 0x02, 0x03, 0x04, 0x05, 0x06, 0xFF]

    public static func discover(
        interfaces: [(info: HIDInterfaceInfo, client: HIDPPClient)],
        swid: UInt8 = HIDPPCodec.defaultSWID
    ) -> LogitechDiscoveryReport {
        var devices: [DiscoveredLogitechDevice] = []
        var sawTimeout = false
        var failures: [String] = []
        for interface in interfaces {
            for devIdx in probeIndices {
                switch probeDevIdx(
                    client: interface.client,
                    info: interface.info,
                    devIdx: devIdx,
                    swid: swid
                ) {
                case let .online(device):
                    devices.append(
                        DiscoveredLogitechDevice(
                            device: device,
                            devIdx: devIdx,
                            client: interface.client,
                            interfaceInfo: interface.info
                        )
                    )
                case .timeout:
                    sawTimeout = true
                case let .failed(message):
                    failures.append("devIdx \(HexFormat.hex8(devIdx)): \(message)")
                case .absent:
                    break
                }
            }
        }
        return LogitechDiscoveryReport(devices: devices, sawTimeout: sawTimeout, failures: failures)
    }

    public static func probeDevIdx(
        client: HIDPPClient,
        info: HIDInterfaceInfo,
        devIdx: UInt8,
        swid: UInt8 = HIDPPCodec.defaultSWID
    ) -> DevIdxProbeOutcome {
        let ping = HIDPPRequest(
            devIdx: devIdx,
            featIdx: 0x00,
            featureID: 0x0000,
            function: 1,
            swid: swid,
            params: (0x00, 0x00, LogitechProber.defaultPingByte)
        )
        let version: HIDPPProtocolVersion
        do {
            let payload = try client.sendRequest(ping)
            version = try HIDPPCodec.decodeProtocolVersion(
                payload: payload,
                expectedPingByte: LogitechProber.defaultPingByte
            )
        } catch HIDPPError.timeout {
            return .timeout
        } catch HIDPPError.hidpp10Error, HIDPPError.hidpp20Error {
            return .absent
        } catch {
            return .failed(error.localizedDescription)
        }

        guard version.major >= 2 else {
            return .absent
        }

        let name = (try? readDeviceName(client: client, devIdx: devIdx, swid: swid)) ?? nil
        let device = MouseDevice(
            id: MouseDeviceID.logitech(info: info, devIdx: devIdx),
            vendor: .logitech,
            modelName: name,
            connection: MouseDeviceID.connection(info: info, devIdx: devIdx),
            online: true
        )
        return .online(device)
    }

    /// Ping one devIdx and distinguish a sleeping mouse from an empty slot.
    /// `0x08 ERR_UNKNOWN_DEVICE` is offline. A timeout is sleeping. Other HID++
    /// errors stay absent, matching `probeDevIdx` for discovery.
    public static func classifyDevIdx(
        client: HIDPPClient,
        info: HIDInterfaceInfo,
        devIdx: UInt8,
        swid: UInt8 = HIDPPCodec.defaultSWID
    ) -> SlotProbe {
        let ping = HIDPPRequest(
            devIdx: devIdx,
            featIdx: 0x00,
            featureID: 0x0000,
            function: 1,
            swid: swid,
            params: (0x00, 0x00, LogitechProber.defaultPingByte)
        )
        let version: HIDPPProtocolVersion
        do {
            let payload = try client.sendRequest(ping)
            version = try HIDPPCodec.decodeProtocolVersion(
                payload: payload,
                expectedPingByte: LogitechProber.defaultPingByte
            )
        } catch let error as HIDPPError {
            switch error {
            case .timeout:
                return .sleeping
            case let .hidpp10Error(code, _), let .hidpp20Error(code, _):
                return code == 0x08 ? .offline : .absent
            default:
                return .failed(error.localizedDescription)
            }
        } catch {
            return .failed(error.localizedDescription)
        }

        guard version.major >= 2 else {
            return .absent
        }

        let name = (try? readDeviceName(client: client, devIdx: devIdx, swid: swid)) ?? nil
        let device = MouseDevice(
            id: MouseDeviceID.logitech(info: info, devIdx: devIdx),
            vendor: .logitech,
            modelName: name,
            connection: MouseDeviceID.connection(info: info, devIdx: devIdx),
            online: true
        )
        return .online(device, protocolVersion: "\(version.major).\(version.minor)")
    }

    private static func readDeviceName(
        client: HIDPPClient,
        devIdx: UInt8,
        swid: UInt8
    ) throws -> String? {
        let feature = HIDPPRequest(
            devIdx: devIdx,
            featIdx: 0x00,
            featureID: 0x0000,
            function: 0,
            swid: swid,
            params: (0x00, 0x05, 0x00)
        )
        let featurePayload = try client.sendRequest(feature)
        let resolved = try HIDPPCodec.decodeGetFeature(payload: featurePayload)
        guard resolved.featureIndex != 0 else { return nil }
        let nameIdx = resolved.featureIndex
        let lenPayload = try client.sendRequest(
            HIDPPRequest(
                devIdx: devIdx,
                featIdx: nameIdx,
                featureID: 0x0005,
                function: 0,
                swid: swid
            )
        )
        let expectedLength = try HIDPPCodec.decodeDeviceNameLength(payload: lenPayload)
        if expectedLength == 0 {
            return ""
        }
        var nameBytes: [UInt8] = []
        var charIndex = 0
        while nameBytes.count < expectedLength && charIndex < 255 {
            let chunkPayload = try client.sendRequest(
                HIDPPRequest(
                    devIdx: devIdx,
                    featIdx: nameIdx,
                    featureID: 0x0005,
                    function: 1,
                    swid: swid,
                    params: (UInt8(charIndex), 0, 0)
                )
            )
            let result = HIDPPCodec.appendDeviceNameChunk(
                payload: chunkPayload,
                into: &nameBytes,
                expectedLength: expectedLength
            )
            if result.reachedNullTerminator || result.bytesAdded == 0 {
                break
            }
            charIndex += result.bytesAdded
        }
        return HIDPPCodec.finalizeDeviceName(nameBytes)
    }
}

public enum MouseDeviceID {
    public static func logitech(info: HIDInterfaceInfo, devIdx: UInt8) -> String {
        let usagePage = info.primaryUsagePage ?? info.deviceUsagePairs.first?.usagePage ?? 0
        let usage = info.primaryUsage ?? info.deviceUsagePairs.first?.usage ?? 0
        let iface = String(format: "%04x:%04x", usagePage, usage)
        let dev = String(format: "%02x", devIdx)
        if let serial = info.serialNumber, !serial.isEmpty {
            let safe = String(serial.map { character in
                character.isLetter || character.isNumber ? character : "-"
            })
            return "logi:sn:\(safe):\(iface):\(dev)"
        }
        let location = String(format: "%08x", info.locationID ?? 0)
        let product = String(format: "%04x:%04x", info.vendorID, info.productID)
        return "logi:loc:\(location):\(product):\(iface):\(dev)"
    }

    public static func connection(info: HIDInterfaceInfo, devIdx: UInt8) -> MouseConnection {
        let transport = (info.transport ?? "").lowercased()
        if transport.contains("bluetooth") {
            return .bluetooth
        }
        if devIdx == 0xFF {
            return .wired
        }
        return .receiver
    }
}
