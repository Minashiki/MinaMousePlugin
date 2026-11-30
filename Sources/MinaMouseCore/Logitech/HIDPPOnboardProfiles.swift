import Foundation

/// Read-only view of HID++ feature `0x8100` onboard profile memory.
/// Function 12 (`setCurrentDpiIndex`) is a separate runtime write and is not parsed here.
///
/// Function numbers follow libratbag `src/hidpp20.c` (`CMD_ONBOARD_PROFILES_*`)
/// and Solaar `lib/logitech_receiver/settings_templates.py` (`OnboardProfiles`),
/// which calls fn3 (`0x30`) and fn4 (`0x40`). Formats 0x01–0x05 use the field
/// offsets in Solaar `OnboardProfile.from_bytes`. libratbag addresses ROM
/// profile sectors as `HIDPP20_ROM_PROFILES_G402 + i + 1`, starting at
/// `0x0101`. This reader does not implement that ROM fallback.
public enum OnboardMemory {
    /// `HIDPP20_ONBOARD_PROFILES_MEMORY_TYPE_G402`
    public static let g402Model: UInt8 = 0x01
    /// `HIDPP20_USER_PROFILES_G402`
    public static let userDirectorySector: UInt16 = 0x0000
    /// `HIDPP20_PROFILE_DIR_END`
    public static let directoryEnd: UInt16 = 0xFFFF
    /// `HIDPP20_ONBOARD_PROFILES_PROFILE_TYPE_*` values accepted by
    /// `hidpp20_onboard_profiles_validate`.
    public static let supportedProfileFormats: Set<UInt8> = [0x01, 0x02, 0x03, 0x04, 0x05]
    public static let maxReads = 64

    public static func profileFormatName(_ id: UInt8) -> String {
        switch id {
        case 0x01: return "G402"
        case 0x02: return "G303"
        case 0x03: return "G900"
        case 0x04: return "G915"
        case 0x05: return "G502X"
        default: return "unknown"
        }
    }
}

/// Sector and offset checks for `0x8100` function 5.
/// A sector is allowed only after the driver names the G402 directory, or a
/// directory entry whose sector is not `0x0000` and is below the fn0 sector
/// count. A read also requires `offset >= 0`, `offset <= 0xFFFF`,
/// `offset + 16 <= sectorSize`, and either 16-byte alignment or
/// `offset == sectorSize - 16`. `sectorSize < 16` rejects every read.
/// One run may authorize at most 64 reads.
public struct OnboardMemoryGate: Sendable {
    public private(set) var allowedSectors: Set<UInt16>
    public let sectorSize: Int
    public private(set) var completedReads = 0

    public init(allowedSectors: Set<UInt16>, sectorSize: Int) {
        self.allowedSectors = allowedSectors
        self.sectorSize = sectorSize
    }

    public mutating func allow(_ sector: UInt16) {
        allowedSectors.insert(sector)
    }

    public mutating func authorize(sector: UInt16, offset: Int) throws {
        guard allowedSectors.contains(sector) else {
            throw HIDPPError.onboardSectorNotAllowed(sector: sector)
        }
        guard sectorSize >= 16,
              offset >= 0,
              offset <= 0xFFFF,
              offset + 16 <= sectorSize
        else {
            throw HIDPPError.onboardOffsetOutOfRange(offset: offset, sectorSize: sectorSize)
        }
        guard offset % 16 == 0 || offset == sectorSize - 16 else {
            throw HIDPPError.onboardOffsetMisaligned(offset: offset)
        }
        guard completedReads < OnboardMemory.maxReads else {
            throw HIDPPError.onboardReadBudgetExceeded(
                completedReads: completedReads,
                sector: sector,
                offset: offset
            )
        }
        completedReads += 1
    }

    /// Aligned offsets whose 16-byte window stays inside `sectorSize`.
    /// When the size is not a multiple of 16, `sectorSize - 16` is appended.
    /// That is the tail libratbag uses in `hidpp20_onboard_profiles_read_sector`:
    /// `offset = (sector_size - offset < 16) ? sector_size - 16 : offset`.
    public static func readOffsets(sectorSize: Int) -> [Int] {
        guard sectorSize >= 16 else { return [] }
        var offsets: [Int] = []
        var offset = 0
        while offset + 16 <= sectorSize {
            offsets.append(offset)
            offset += 16
        }
        if sectorSize % 16 != 0 {
            let tail = sectorSize - 16
            if tail >= 0, !offsets.contains(tail) {
                offsets.append(tail)
            }
        }
        return offsets
    }
}

public struct OnboardProfilesInfo: Codable, Equatable, Sendable {
    public let memoryModelID: UInt8
    public let profileFormatID: UInt8
    public let macroFormatID: UInt8
    public let profileCount: Int
    public let romProfileCount: Int
    public let buttonCount: Int
    public let sectorCount: Int
    public let sectorSize: Int
    public let mechanicalLayout: UInt8
    public let variousInfo: UInt8
    public let hasGShift: Bool
    public let hasDPIShift: Bool
    public let corded: Bool
    public let wireless: Bool

    public var profileFormatSupported: Bool {
        OnboardMemory.supportedProfileFormats.contains(profileFormatID)
    }
}

public struct OnboardCurrentProfile: Codable, Equatable, Sendable {
    public let unknown: UInt8
    public let profileIndex: UInt8
}

/// Solaar `OnboardProfiles.rw_class.read` (`settings_templates.py`) calls fn4
/// (`0x40`) and treats the first two bytes as a big-endian sector number.
/// A directory entry with that sector is the current profile. Any other value
/// is reported as-is and is not guessed into a user-directory index.
public struct OnboardProfileIndexInterpretation: Codable, Equatable, Sendable {
    public let rawUnknown: UInt8
    public let rawIndex: UInt8
    public let sector: UInt16
    public let matchedEntry: Int?

    public static func interpret(
        unknown: UInt8,
        rawIndex: UInt8,
        directory: [OnboardDirectoryEntry]
    ) -> OnboardProfileIndexInterpretation {
        let sector = (UInt16(unknown) << 8) | UInt16(rawIndex)
        let matched = directory.first { $0.sector == sector }?.index
        return OnboardProfileIndexInterpretation(
            rawUnknown: unknown,
            rawIndex: rawIndex,
            sector: sector,
            matchedEntry: matched
        )
    }

    /// Enabled current entry, then other enabled entries, then the disabled
    /// current entry, then the other disabled entries.
    public static func readOrder(
        directory: [OnboardDirectoryEntry],
        interpretation: OnboardProfileIndexInterpretation
    ) -> [Int] {
        var order: [Int] = []
        func add(_ entry: OnboardDirectoryEntry) {
            guard !order.contains(entry.index) else { return }
            order.append(entry.index)
        }
        let matched = interpretation.matchedEntry.flatMap { index in
            directory.first { $0.index == index }
        }
        if let matched, matched.enabled {
            add(matched)
        }
        for entry in directory where entry.enabled {
            add(entry)
        }
        if let matched, !matched.enabled {
            add(matched)
        }
        for entry in directory where !entry.enabled {
            add(entry)
        }
        return order
    }
}

public struct OnboardDirectoryEntry: Codable, Equatable, Sendable {
    public let index: Int
    public let sector: UInt16
    public let enabledByte: UInt8
    public let enabled: Bool
    public let reserved: UInt8
}

public struct OnboardSectorRecord: Codable, Equatable, Sendable {
    public let sector: UInt16
    public let data: [UInt8]
    public let sectorSize: Int
    public let complete: Bool
    public let crcComputed: UInt16?
    public let crcStored: UInt16?
    /// Nil when the sector is incomplete or overlapping reads disagreed.
    /// A conflict means the stored comparison is not trusted.
    public let crcMatches: Bool?
    /// Absolute offsets where a later read disagreed with the first byte kept.
    public let conflictOffsets: [Int]

    static func assemble(
        sector: UInt16,
        sectorSize: Int,
        chunks: [(offset: Int, bytes: [UInt8])]
    ) -> OnboardSectorRecord {
        guard sectorSize > 0 else {
            return OnboardSectorRecord(
                sector: sector,
                data: [],
                sectorSize: sectorSize,
                complete: false,
                crcComputed: nil,
                crcStored: nil,
                crcMatches: nil,
                conflictOffsets: []
            )
        }
        var buffer = [UInt8](repeating: 0, count: sectorSize)
        var covered = [Bool](repeating: false, count: sectorSize)
        var conflictOffsets: [Int] = []
        for (offset, bytes) in chunks {
            for (index, byte) in bytes.enumerated() {
                let position = offset + index
                guard position >= 0, position < sectorSize else { continue }
                if covered[position] {
                    if buffer[position] != byte, !conflictOffsets.contains(position) {
                        conflictOffsets.append(position)
                    }
                } else {
                    buffer[position] = byte
                    covered[position] = true
                }
            }
        }
        let complete = covered.allSatisfy { $0 }
        let prefixLength = covered.firstIndex(of: false) ?? sectorSize
        let data = complete ? buffer : Array(buffer.prefix(prefixLength))
        guard complete, sectorSize >= 2 else {
            return OnboardSectorRecord(
                sector: sector,
                data: data,
                sectorSize: sectorSize,
                complete: complete,
                crcComputed: nil,
                crcStored: nil,
                crcMatches: nil,
                conflictOffsets: conflictOffsets
            )
        }
        let computed = HIDPPCodec.crcCCITT(buffer.prefix(sectorSize - 2))
        let stored = (UInt16(buffer[sectorSize - 2]) << 8) | UInt16(buffer[sectorSize - 1])
        return OnboardSectorRecord(
            sector: sector,
            data: data,
            sectorSize: sectorSize,
            complete: true,
            crcComputed: computed,
            crcStored: stored,
            crcMatches: conflictOffsets.isEmpty ? computed == stored : nil,
            conflictOffsets: conflictOffsets
        )
    }
}

public struct OnboardProfileReading: Codable, Equatable, Sendable {
    public let directoryIndex: Int
    public let sector: UInt16
    public let enabled: Bool
    public let reportRateRaw: UInt8
    public let defaultSlot: Int
    public let shiftSlot: Int
    public let slots: [Int]
    public let crcMatches: Bool?

    public func dpi(at slot: Int) -> Int? {
        guard slot >= 0, slot < slots.count else { return nil }
        return slots[slot]
    }
}

public struct OnboardByteHit: Codable, Equatable, Sendable {
    public let dpi: Int
    public let sector: UInt16
    public let offset: Int
    public let littleEndian: Bool
}

public struct OnboardDPIHit: Codable, Equatable, Sendable {
    public let dpi: Int
    public let directoryIndex: Int
    public let sector: UInt16
    public let slot: Int
    public let roles: [String]
}

public struct OnboardReadStop: Codable, Equatable, Sendable {
    public let completedReads: Int
    public let sector: UInt16
    public let offset: Int
}

public struct OnboardConfiguration: Codable, Equatable, Sendable {
    public let info: OnboardProfilesInfo
    public let mode: OnboardMode
    public let modeRaw: UInt8
    public let currentProfile: OnboardCurrentProfile
    public let profileIndex: OnboardProfileIndexInterpretation
    public let currentDPIIndex: UInt8
    public let directory: [OnboardDirectoryEntry]
    public let directoryTrusted: Bool
    /// Entries from a CRC-valid sector, or from a readable prefix whose CRC
    /// bytes were not in the aligned read. A CRC mismatch does not follow.
    public let directoryFollowed: Bool
    public let sectors: [OnboardSectorRecord]
    public let profiles: [OnboardProfileReading]
    public let dpiHits: [OnboardDPIHit]
    public let byteHits: [OnboardByteHit]
    public let readsCompleted: Int
    public let readStop: OnboardReadStop?
    public let note: String?
}

public enum OnboardDumpWriter {
    public static func write(sectors: [OnboardSectorRecord], to directoryPath: String) throws {
        let manager = FileManager.default
        try manager.createDirectory(atPath: directoryPath, withIntermediateDirectories: true)
        for sector in sectors {
            let name = String(format: "sector_%04X.hex", sector.sector)
            let path = (directoryPath as NSString).appendingPathComponent(name)
            let text = HexFormat.spacedHex(sector.data) + "\n"
            try text.write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}

extension HIDPPCodec {
    /// Logitech's CRC-16/CCITT, seed `0xFFFF`.
    /// `hidpp_crc_ccitt` in libratbag `src/hidpp-generic.c`. The check value
    /// for the ASCII string `123456789` is `0x29B1`.
    public static func crcCCITT<S: Sequence>(_ bytes: S) -> UInt16 where S.Element == UInt8 {
        var crc: UInt16 = 0xFFFF
        for byte in bytes {
            let temp: UInt16 = (crc >> 8) ^ UInt16(byte)
            crc = crc << 8
            var quick: UInt16 = temp ^ (temp >> 4)
            crc ^= quick
            quick = quick << 5
            crc ^= quick
            quick = quick << 7
            crc ^= quick
        }
        return crc
    }

    /// `hidpp20_onboard_profiles_info`, sector size big-endian.
    public static func decodeOnboardProfilesInfo(payload: [UInt8]) throws -> OnboardProfilesInfo {
        guard payload.count >= 16 else {
            throw HIDPPError.malformedPacket(
                "getProfilesDesc payload is \(payload.count) bytes; the 16-byte descriptor is required"
            )
        }
        let layout = payload[9]
        let various = payload[10]
        let connection = various & 0x07
        return OnboardProfilesInfo(
            memoryModelID: payload[0],
            profileFormatID: payload[1],
            macroFormatID: payload[2],
            profileCount: Int(payload[3]),
            romProfileCount: Int(payload[4]),
            buttonCount: Int(payload[5]),
            sectorCount: Int(payload[6]),
            sectorSize: (Int(payload[7]) << 8) | Int(payload[8]),
            mechanicalLayout: layout,
            variousInfo: various,
            hasGShift: (layout & 0x03) == 0x02,
            hasDPIShift: ((layout & 0x0C) >> 2) == 0x02,
            corded: connection == 1 || connection == 4,
            wireless: connection == 2 || connection == 4
        )
    }

    /// Solaar `OnboardProfiles.rw_class.read` treats these two bytes as a
    /// big-endian sector number. libratbag names byte 0 unknown and byte 1 an index.
    public static func decodeCurrentProfile(payload: [UInt8]) throws -> OnboardCurrentProfile {
        guard payload.count >= 2 else {
            throw HIDPPError.malformedPacket(
                "getCurrentProfile payload is \(payload.count) bytes; expected at least 2"
            )
        }
        return OnboardCurrentProfile(unknown: payload[0], profileIndex: payload[1])
    }

    /// `hidpp20_onboard_profiles_get_current_dpi_index` returns `parameters[0]`.
    public static func decodeCurrentDpiIndex(payload: [UInt8]) throws -> UInt8 {
        guard let index = payload.first else {
            throw HIDPPError.malformedPacket("getCurrentDpiIndex payload is empty")
        }
        return index
    }

    /// Directory records are 4 bytes: big-endian sector, enabled byte, reserved.
    /// `HIDPP20_PROFILE_DIR_ENABLED` is the enabled byte's offset. `0xFFFF` ends the list.
    public static func decodeProfileDirectory(data: [UInt8], profileCount: Int) -> [OnboardDirectoryEntry] {
        guard profileCount > 0 else { return [] }
        var entries: [OnboardDirectoryEntry] = []
        let limit = min(profileCount, data.count / 4)
        for index in 0..<limit {
            let base = index * 4
            let sector = (UInt16(data[base]) << 8) | UInt16(data[base + 1])
            if sector == OnboardMemory.directoryEnd {
                break
            }
            let enabledByte = data[base + 2]
            entries.append(
                OnboardDirectoryEntry(
                    index: index,
                    sector: sector,
                    enabledByte: enabledByte,
                    enabled: enabledByte != 0,
                    reserved: data[base + 3]
                )
            )
        }
        return entries
    }

    /// Five little-endian DPI slots at offset 3. Default and shift are slot indexes.
    /// Same offsets in `hidpp20_onboard_profiles_parse_profile` and Solaar `OnboardProfile.from_bytes`.
    public static func decodeOnboardProfileDPI(data: [UInt8]) throws -> (
        reportRateRaw: UInt8,
        defaultSlot: Int,
        shiftSlot: Int,
        slots: [Int]
    ) {
        guard data.count >= 13 else {
            throw HIDPPError.malformedPacket(
                "onboard profile sector has \(data.count) bytes; DPI slots need 13"
            )
        }
        let slots = (0..<5).map { index in
            let offset = 3 + index * 2
            return Int(data[offset]) | (Int(data[offset + 1]) << 8)
        }
        return (data[0], Int(data[1]), Int(data[2]), slots)
    }

    public static func dpiHits(
        values: [Int],
        profiles: [OnboardProfileReading],
        currentEntry: Int?,
        currentDPIIndex: UInt8
    ) -> [OnboardDPIHit] {
        var hits: [OnboardDPIHit] = []
        for value in values {
            for profile in profiles {
                for (slot, slotValue) in profile.slots.enumerated() where slotValue == value {
                    var roles = ["slot"]
                    if profile.defaultSlot == slot { roles.append("default") }
                    if profile.shiftSlot == slot { roles.append("shift") }
                    if currentEntry == profile.directoryIndex, Int(currentDPIIndex) == slot {
                        roles.append("current")
                    }
                    hits.append(
                        OnboardDPIHit(
                            dpi: value,
                            directoryIndex: profile.directoryIndex,
                            sector: profile.sector,
                            slot: slot,
                            roles: roles
                        )
                    )
                }
            }
        }
        return hits
    }

    /// Looks for 800 and 1600 as little-endian uint16 values in profile sectors.
    /// The directory sector `0x0000` is skipped. This is not a profile-format
    /// decode: format ids outside libratbag's 0x01...0x05 stay undecoded.
    public static func bytePatternHits(values: [Int], sectors: [OnboardSectorRecord]) -> [OnboardByteHit] {
        var hits: [OnboardByteHit] = []
        for value in values where value >= 0 && value <= 0xFFFF {
            let little = [UInt8(value & 0xFF), UInt8((value >> 8) & 0xFF)]
            for sector in sectors where sector.sector != OnboardMemory.userDirectorySector {
                let data = sector.data
                if data.count < 2 { continue }
                for offset in 0..<(data.count - 1) where Array(data[offset..<offset + 2]) == little {
                    hits.append(
                        OnboardByteHit(
                            dpi: value,
                            sector: sector.sector,
                            offset: offset,
                            littleEndian: true
                        )
                    )
                }
            }
        }
        return hits
    }
}
