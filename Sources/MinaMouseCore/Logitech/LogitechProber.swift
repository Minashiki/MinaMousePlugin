import Foundation

public final class HIDPPClient {
    private let transport: HIDPPReportTransport
    private let swid: UInt8
    private let timeoutMs: Int
    private let verboseLog: ((String) -> Void)?
    private var featureIndexTable: [UInt8: [UInt16: UInt8]] = [:]

    public init(
        transport: HIDPPReportTransport,
        swid: UInt8 = HIDPPCodec.defaultSWID,
        timeoutMs: Int = 1000,
        verboseLog: ((String) -> Void)? = nil
    ) {
        self.transport = transport
        self.swid = swid
        self.timeoutMs = timeoutMs
        self.verboseLog = verboseLog
    }

    public func resolvedFeatureIndex(devIdx: UInt8, featureID: UInt16) -> UInt8? {
        featureIndexTable[devIdx]?[featureID]
    }

    /// Single entry point for all outgoing HID++ requests.
    /// Enforces the M1 read-only whitelist and featureID <-> featIdx binding before encoding or transmitting.
    public func sendRequest(_ request: HIDPPRequest) throws -> [UInt8] {
        try HIDPPWhitelist.validate(featureID: request.featureID, function: request.function)
        try HIDPPCodec.validateStaticFeatureIndexInvariant(request)

        if request.featureID == 0x0000 && request.featIdx == 0x00 && request.function == 1 {
            featureIndexTable.removeValue(forKey: request.devIdx)
        } else if request.featureID != 0x0000 {
            guard let boundIdx = featureIndexTable[request.devIdx]?[request.featureID] else {
                throw HIDPPError.featureIndexMismatch(
                    featureID: request.featureID,
                    expectedFeatIdx: nil,
                    actualFeatIdx: request.featIdx,
                    reason: "Feature index not resolved for devIdx \(HexFormat.hex8(request.devIdx))"
                )
            }
            guard boundIdx == request.featIdx else {
                throw HIDPPError.featureIndexMismatch(
                    featureID: request.featureID,
                    expectedFeatIdx: boundIdx,
                    actualFeatIdx: request.featIdx,
                    reason: "Bound featIdx does not match request"
                )
            }
        }

        let bytes = try HIDPPCodec.encodeShortRequest(request)
        let response = try transport.sendAndReceive(
            requestBytes: bytes,
            timeoutMs: timeoutMs,
            verboseLog: verboseLog
        ) { incoming in
            HIDPPCodec.matchResponse(
                incoming,
                expectedDevIdx: request.devIdx,
                expectedFeatIdx: request.featIdx,
                expectedFunction: request.function,
                expectedSWID: request.swid
            )
        }

        switch response {
        case let .success(_, payload):
            if request.featureID == 0x0000 && request.featIdx == 0x00 && request.function == 0 {
                let queriedFeatureID = (UInt16(request.params.0) << 8) | UInt16(request.params.1)
                if let resolvedIdx = payload.first,
                   resolvedIdx != 0x00,
                   queriedFeatureID != 0x0000,
                   HIDPPWhitelist.allowedFeatureIDs.contains(queriedFeatureID)
                {
                    featureIndexTable[request.devIdx, default: [:]][queriedFeatureID] = resolvedIdx
                }
            }
            return payload
        case let .hidpp10Error(code, name):
            throw HIDPPError.hidpp10Error(code: code, name: name)
        case let .hidpp20Error(code, name):
            throw HIDPPError.hidpp20Error(code: code, name: name)
        }
    }
}

public enum LogitechProber {
    public static let probeDeviceIndices: [UInt8] = [0xFF, 0x01, 0x02, 0x03, 0x04, 0x05, 0x06]
    public static let defaultPingByte: UInt8 = 0xAA

    public static func probe(
        transport: HIDPPReportTransport,
        timeoutMs: Int = 1000,
        swid: UInt8 = HIDPPCodec.defaultSWID,
        verboseLog: ((String) -> Void)? = nil
    ) -> [HIDPPDeviceProbeResult] {
        let client = HIDPPClient(
            transport: transport,
            swid: swid,
            timeoutMs: timeoutMs,
            verboseLog: verboseLog
        )
        return probeDeviceIndices.map { devIdx in
            probeSingleDevice(client: client, devIdx: devIdx, swid: swid)
        }
    }

    public static func probeSingleDevice(
        client: HIDPPClient,
        devIdx: UInt8,
        swid: UInt8 = HIDPPCodec.defaultSWID
    ) -> HIDPPDeviceProbeResult {
        // 1. Ping via IRoot (0x0000) fn1 getProtocolVersion
        let pingReq = HIDPPRequest(
            devIdx: devIdx,
            featIdx: 0x00,
            featureID: 0x0000,
            function: 1,
            swid: swid,
            params: (0x00, 0x00, defaultPingByte)
        )

        let version: HIDPPProtocolVersion
        do {
            let payload = try client.sendRequest(pingReq)
            version = try HIDPPCodec.decodeProtocolVersion(
                payload: payload,
                expectedPingByte: defaultPingByte
            )
        } catch let HIDPPError.hidpp10Error(code, name) {
            return HIDPPDeviceProbeResult(
                devIdx: devIdx,
                status: .hidpp10OrOffline,
                errorCode: code,
                errorName: name,
                message: "HID++ 1.0 device or offline"
            )
        } catch let HIDPPError.hidpp20Error(code, name) {
            return HIDPPDeviceProbeResult(
                devIdx: devIdx,
                status: .hidpp20Error,
                errorCode: code,
                errorName: name,
                message: "HID++ 2.0 error during ping"
            )
        } catch HIDPPError.timeout {
            return HIDPPDeviceProbeResult(
                devIdx: devIdx,
                status: .noResponse,
                message: "无响应（可能设备未配对或处于休眠状态，请尝试移动鼠标）"
            )
        } catch {
            return HIDPPDeviceProbeResult(
                devIdx: devIdx,
                status: .transportError,
                message: error.localizedDescription
            )
        }

        guard version.major >= 2 else {
            return HIDPPDeviceProbeResult(
                devIdx: devIdx,
                status: .hidpp10OrOffline,
                protocolMajor: version.major,
                protocolMinor: version.minor,
                pingByteMatched: version.pingMatched,
                message: "Protocol version < 2.0"
            )
        }

        // 2. Feature Table: IRoot fn0 getFeature(0x0001)
        var features: [HIDPPFeatureEntry] = []
        var featureFailures: [HIDPPFeatureReadFailure] = []
        var expectedFeatureCount: Int?
        var featureTableError: String?

        do {
            let featureSetInfo = try queryFeature(
                client: client,
                devIdx: devIdx,
                swid: swid,
                featureID: 0x0001
            )
            if featureSetInfo.featureIndex == 0 {
                featureTableError = "FEATURE_SET (0x0001) not supported (index 0)"
            } else {
                let fsIdx = featureSetInfo.featureIndex
                let countReq = HIDPPRequest(
                    devIdx: devIdx,
                    featIdx: fsIdx,
                    featureID: 0x0001,
                    function: 0,
                    swid: swid
                )
                do {
                    let countPayload = try client.sendRequest(countReq)
                    let count = try HIDPPCodec.decodeFeatureSetCount(payload: countPayload)
                    expectedFeatureCount = Int(count)
                    if count >= 1 {
                        for i in 1...count {
                            let idReq = HIDPPRequest(
                                devIdx: devIdx,
                                featIdx: fsIdx,
                                featureID: 0x0001,
                                function: 1,
                                swid: swid,
                                params: (i, 0, 0)
                            )
                            do {
                                let idPayload = try client.sendRequest(idReq)
                                let decoded = try HIDPPCodec.decodeFeatureID(index: i, payload: idPayload)
                                let entry = HIDPPFeatureEntry(
                                    index: decoded.index,
                                    featureID: decoded.featureID,
                                    name: HIDPPFeatureTable.name(for: decoded.featureID),
                                    typeFlags: decoded.typeFlags,
                                    typeFlagNames: HIDPPFeatureTable.typeFlagDescriptions(decoded.typeFlags),
                                    version: decoded.version
                                )
                                features.append(entry)
                            } catch {
                                featureFailures.append(
                                    HIDPPFeatureReadFailure(
                                        index: i,
                                        error: error.localizedDescription
                                    )
                                )
                            }
                        }
                    }
                } catch {
                    featureTableError = "IFeatureSet.getCount failed: \(error.localizedDescription)"
                }
            }
        } catch {
            featureTableError = "IRoot.getFeature(0x0001) failed: \(error.localizedDescription)"
        }

        // 3. Device Name & Type: IRoot fn0 getFeature(0x0005)
        var deviceName: String?
        var deviceType: String?
        if let nameFeature = try? queryFeature(
            client: client,
            devIdx: devIdx,
            swid: swid,
            featureID: 0x0005
        ), nameFeature.featureIndex != 0 {
            let nameIdx = nameFeature.featureIndex
            let lenReq = HIDPPRequest(
                devIdx: devIdx,
                featIdx: nameIdx,
                featureID: 0x0005,
                function: 0,
                swid: swid
            )
            if let lenPayload = try? client.sendRequest(lenReq),
               let expectedLength = try? HIDPPCodec.decodeDeviceNameLength(payload: lenPayload)
            {
                if expectedLength == 0 {
                    deviceName = ""
                } else {
                    var nameBytes: [UInt8] = []
                    var charIndex = 0
                    while nameBytes.count < expectedLength && charIndex < 255 {
                        let chunkReq = HIDPPRequest(
                            devIdx: devIdx,
                            featIdx: nameIdx,
                            featureID: 0x0005,
                            function: 1,
                            swid: swid,
                            params: (UInt8(charIndex), 0, 0)
                        )
                        guard let chunkPayload = try? client.sendRequest(chunkReq) else {
                            break
                        }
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
                    deviceName = HIDPPCodec.finalizeDeviceName(nameBytes)
                }
            }

            let typeReq = HIDPPRequest(
                devIdx: devIdx,
                featIdx: nameIdx,
                featureID: 0x0005,
                function: 2,
                swid: swid
            )
            if let typePayload = try? client.sendRequest(typeReq),
               let decodedType = try? HIDPPCodec.decodeDeviceType(payload: typePayload)
            {
                deviceType = decodedType
            }
        }

        let summary = buildSummary(
            devIdx: devIdx,
            deviceName: deviceName,
            deviceType: deviceType,
            features: features,
            featureCountTotal: expectedFeatureCount,
            featureTableError: featureTableError
        )

        return HIDPPDeviceProbeResult(
            devIdx: devIdx,
            status: .hidpp20,
            protocolMajor: version.major,
            protocolMinor: version.minor,
            pingByteMatched: version.pingMatched,
            deviceName: deviceName,
            deviceType: deviceType,
            expectedFeatureCount: expectedFeatureCount,
            featureTableError: featureTableError,
            features: features,
            featureFailures: featureFailures,
            summary: summary
        )
    }

    private static func queryFeature(
        client: HIDPPClient,
        devIdx: UInt8,
        swid: UInt8,
        featureID: UInt16
    ) throws -> HIDPPGetFeatureResponse {
        let msb = UInt8((featureID >> 8) & 0xFF)
        let lsb = UInt8(featureID & 0xFF)
        let req = HIDPPRequest(
            devIdx: devIdx,
            featIdx: 0x00,
            featureID: 0x0000,
            function: 0,
            swid: swid,
            params: (msb, lsb, 0x00)
        )
        let payload = try client.sendRequest(req)
        return try HIDPPCodec.decodeGetFeature(payload: payload)
    }

    public static func buildSummary(
        devIdx: UInt8,
        deviceName: String?,
        deviceType: String?,
        features: [HIDPPFeatureEntry],
        featureCountTotal: Int? = nil,
        featureTableError: String? = nil
    ) -> HIDPPDeviceSummary {
        let batteryIDs: Set<UInt16> = [0x1000, 0x1001, 0x1004]
        let dpiIDs: Set<UInt16> = [0x2201, 0x2202]

        let batteryFeatures = features
            .filter { batteryIDs.contains($0.featureID) }
            .map { "\($0.featureIDHex) (\($0.name))" }
        let dpiFeatures = features
            .filter { dpiIDs.contains($0.featureID) }
            .map { "\($0.featureIDHex) (\($0.name))" }
        let onboard = features.contains { $0.featureID == 0x8100 }

        return HIDPPDeviceSummary(
            devIdx: devIdx,
            deviceName: deviceName,
            deviceType: deviceType,
            batteryFeatures: batteryFeatures,
            dpiFeatures: dpiFeatures,
            supportsOnboardProfiles: onboard,
            featureCountRead: features.count,
            featureCountTotal: featureCountTotal,
            featureTableError: featureTableError
        )
    }
}
