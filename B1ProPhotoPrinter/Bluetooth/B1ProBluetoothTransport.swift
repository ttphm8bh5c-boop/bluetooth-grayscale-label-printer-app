import CoreBluetooth
import Foundation

/// Rasterized print job ready to be serialized and sent to NIIMBOT B1 Pro.
public struct PrintRasterJob: Sendable {
    public enum Payload: Sendable {
        /// 1-bit MSB-first packed rows (`1` = black, `stride = (width + 7) / 8`).
        case mono1Bit(packedBits: [UInt8])
        /// 4-bit grayscale levels (`0` = white, `15` = black, `width * height` bytes, even `width`).
        case gray16(levels: [UInt8])
    }

    public let width: Int
    public let height: Int
    public let payload: Payload

    public var isGrayscale16: Bool {
        if case .gray16 = payload { return true }
        return false
    }

    public init(width: Int, height: Int, payload: Payload) {
        self.width = width
        self.height = height
        self.payload = payload
    }
}

public struct DiscoveredPrinter: Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let rssi: Int

    public var displayName: String {
        name.isEmpty ? "未命名裝置 (\(id.uuidString.prefix(6)))" : name
    }
}

public struct ConnectedB1Pro: Equatable, Sendable {
    public let peripheralID: UUID
    public let name: String
    public let modelId: UInt16
    public let protocolVersion: Int?

    public var supportedModel: SupportedProModel? {
        SupportedProModel.from(modelId: modelId)
    }

    public var shortModelName: String {
        supportedModel?.shortName ?? "Pro"
    }
}

public enum B1ProConnectionState: Equatable, Sendable {
    case disconnected
    case connecting(String)
    case connected(ConnectedB1Pro)
    case failed(String)

    public var isConnected: Bool {
        if case .connected = self { return true }
        return false
    }

    public var connectedPrinter: ConnectedB1Pro? {
        if case .connected(let info) = self { return info }
        return nil
    }
}

public enum PrintOutcome: Equatable, Sendable {
    case confirmedPrinted
    case ambiguousResult(String)
    case failed(String)
}

private enum B1ProTransportError: LocalizedError {
    case bluetoothUnavailable(String)
    case peripheralNotFound
    case serviceOrCharacteristicMissing
    case timeout(String)
    case disconnected(String)
    case unsupportedModel(UInt16?)
    case printerError(NiimbotPrintErrorCode)

    var errorDescription: String? {
        switch self {
        case .bluetoothUnavailable(let msg): return msg
        case .peripheralNotFound: return "找不到指定的 NIIMBOT B1 Pro / B21 Pro 印表機，請確認已開機且在附近。"
        case .serviceOrCharacteristicMissing: return "此藍牙裝置缺少 NIIMBOT 列印服務特徵。"
        case .timeout(let detail): return "印表機回應逾時（\(detail)）。"
        case .disconnected(let detail): return "藍牙連線中斷（\(detail)）。"
        case .unsupportedModel(let modelId):
            if modelId == B1ProSpecs.standardB1ModelId {
                return "偵測到一般 NIIMBOT B1（203 dpi），本應用僅支援 300 dpi 的 B1 Pro / B21 Pro。"
            } else if let modelId, B1ProSpecs.standardB21ModelIds.contains(modelId) {
                return "偵測到一般 NIIMBOT B21（203 dpi），本應用僅支援 300 dpi 的 B1 Pro / B21 Pro。"
            } else if let modelId {
                return "偵測到不支援的機型（Model ID: \(modelId)），本應用僅支援 NIIMBOT B1 Pro / B21 Pro（300 dpi）。"
            } else {
                return "無法讀取印表機機型 ID，請確認連線的是 NIIMBOT B1 Pro / B21 Pro。"
            }
        case .printerError(let code):
            return code.localizedDescriptionZh
        }
    }
}

/// Manages CoreBluetooth discovery, B1 Pro model verification, paced packet writes, and print job lifecycle.
@MainActor
public final class B1ProBluetoothTransport: NSObject, ObservableObject {
    @Published public private(set) var bluetoothState: CBManagerState = .unknown
    @Published public private(set) var isScanning: Bool = false
    @Published public private(set) var discoveredDevices: [DiscoveredPrinter] = []
    @Published public private(set) var connectionState: B1ProConnectionState = .disconnected
    @Published public private(set) var isPrinting: Bool = false
    @Published public private(set) var lastHeartbeat: B1ProHeartbeat?
    @Published public private(set) var lastRfidInfo: NiimbotRfidInfo?

    public var showAllBluetoothDevices: Bool = false {
        didSet {
            if isScanning {
                restartScan()
            }
        }
    }

    private let settings: AppSettingsStore
    private let serviceUUID = CBUUID(string: B1ProSpecs.serviceUUIDString)
    private let characteristicUUID = CBUUID(string: B1ProSpecs.characteristicUUIDString)
    private let parser = NiimbotResponseParser()

    private var centralManager: CBCentralManager!
    private var peripheralsByID: [UUID: CBPeripheral] = [:]
    private var activePeripheral: CBPeripheral?
    private var activeCharacteristic: CBCharacteristic?

    // Async continuations (MainActor-isolated)
    private var powerOnWaiters: [CheckedContinuation<Void, Error>] = []
    private var connectContinuation: CheckedContinuation<Void, Error>?
    private var readyToWriteContinuation: CheckedContinuation<Void, Error>?
    private var readyToWriteTimeoutTask: Task<Void, Never>?
    private var packetWaiters: [(id: UUID, expected: Set<UInt8>?, continuation: CheckedContinuation<NiimbotIncomingPacket, Error>)] = []

    // Per-print tracking
    private var maxRowSeenDuringPage: UInt16?
    private var printErrorDuringJob: NiimbotPrintErrorCode?
    private var autoReconnectAttempted = false
    private var connectionAttemptID: UInt64 = 0

    /// Pacing interval between unacked control BLE writes (validated for iOS CoreBluetooth + B1 Pro).
    private let writePaceNanoseconds: UInt64 = 10_000_000 // 10 ms
    /// Tighter pacing used when streaming full-MTU packed raster row chunks ahead of thermal printhead feed.
    private let rowStreamPaceNanoseconds: UInt64 = 4_000_000 // 4 ms

    public init(settings: AppSettingsStore) {
        self.settings = settings
        super.init()
        self.centralManager = CBCentralManager(delegate: self, queue: .main)
    }

    // MARK: - Public Connection & Scanning API

    public func startScanning() {
        guard bluetoothState == .poweredOn else {
            if bluetoothState == .poweredOff {
                connectionState = .failed("藍牙尚未開啟，請先開啟 iPhone 藍牙。")
            } else if bluetoothState == .unauthorized {
                connectionState = .failed("尚未授權藍牙權限，請至「設定」允許藍牙存取。")
            }
            return
        }

        discoveredDevices.removeAll()
        isScanning = true
        // NIIMBOT B1 Pro / B21 Pro do not advertise their GATT service UUID in advertisement packets,
        // so we scan broadly and filter by advertised name prefix ("B1" / "B21") unless showAllBluetoothDevices is on.
        centralManager.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    public func stopScanning() {
        isScanning = false
        centralManager?.stopScan()
    }

    private func restartScan() {
        stopScanning()
        startScanning()
    }

    public func reconnectSavedPrinterIfAvailable() async {
        guard !autoReconnectAttempted else { return }
        autoReconnectAttempted = true

        guard let savedID = settings.savedPrinterUUID else { return }
        guard !connectionState.isConnected else { return }

        connectionAttemptID &+= 1
        let attemptID = connectionAttemptID
        do {
            try await ensureBluetoothPoweredOn(timeoutSeconds: 3.0)
            guard attemptID == connectionAttemptID else { return }
            try await connectToPeripheral(
                uuid: savedID,
                displayName: settings.savedPrinterName ?? "NIIMBOT B1 / B21 Pro",
                gattTimeoutSeconds: 3.5,
                attemptID: attemptID
            )
        } catch {
            guard attemptID == connectionAttemptID else { return }
            // Silent fallback to disconnected/status message; user can tap Connect anytime.
            if case .connecting = connectionState {
                connectionState = .disconnected
            }
        }
    }

    public func connect(to device: DiscoveredPrinter) async {
        stopScanning()
        connectionAttemptID &+= 1
        let attemptID = connectionAttemptID
        do {
            try await ensureBluetoothPoweredOn(timeoutSeconds: 3.0)
            guard attemptID == connectionAttemptID else { return }
            try await connectToPeripheral(
                uuid: device.id,
                displayName: device.displayName,
                attemptID: attemptID
            )
        } catch {
            guard attemptID == connectionAttemptID else { return }
            connectionState = .failed(error.localizedDescription)
        }
    }

    public func connectToSavedPrinter() async {
        guard let savedID = settings.savedPrinterUUID else { return }
        stopScanning()
        connectionAttemptID &+= 1
        let attemptID = connectionAttemptID
        do {
            try await ensureBluetoothPoweredOn(timeoutSeconds: 3.0)
            guard attemptID == connectionAttemptID else { return }
            try await connectToPeripheral(
                uuid: savedID,
                displayName: settings.savedPrinterName ?? "NIIMBOT B1 / B21 Pro",
                attemptID: attemptID
            )
        } catch {
            guard attemptID == connectionAttemptID else { return }
            connectionState = .failed(error.localizedDescription)
        }
    }

    public func disconnect() {
        connectionAttemptID &+= 1
        stopScanning()
        let previous = activePeripheral
        activePeripheral = nil
        activeCharacteristic = nil
        lastHeartbeat = nil
        lastRfidInfo = nil
        parser.reset()
        cancelAllWaiters(with: B1ProTransportError.disconnected("使用者已中斷連線"))
        if let peripheral = previous {
            centralManager.cancelPeripheralConnection(peripheral)
        }
        connectionState = .disconnected
    }

    @discardableResult
    public func refreshHeartbeat() async -> B1ProHeartbeat? {
        guard connectionState.isConnected else { return nil }
        do {
            let resp = try await sendAndWait(NiimbotProtocolCodec.heartbeatPacket(type: 0x04), timeoutSeconds: 1.2)
            let activeModelId = connectionState.connectedPrinter?.modelId ?? B1ProSpecs.modelId
            if let hb = NiimbotProtocolCodec.decodeB1ProHeartbeat(
                command: resp.command,
                data: resp.data,
                modelId: activeModelId
            ) {
                lastHeartbeat = hb
                return hb
            }
        } catch {
            // Ignore transient heartbeat timeout
        }
        return lastHeartbeat
    }

    @discardableResult
    public func refreshRfidInfo() async -> NiimbotRfidInfo? {
        guard connectionState.isConnected else { return nil }
        if let resp = try? await sendAndWait(NiimbotProtocolCodec.rfidInfoPacket(), timeoutSeconds: 0.7) {
            let decoded = NiimbotProtocolCodec.decodeRfidInfo(from1BData: resp.data)
            lastRfidInfo = decoded
            if let decoded,
               settings.paperConfig.autoApplyRfidLabelType,
               let detectedType = NiimbotLabelType(rawValue: decoded.consumablesType) {
                settings.paperConfig.labelType = detectedType
            }
            return decoded
        }
        return lastRfidInfo
    }

    // MARK: - Public Print Execution

    public func printLabel(
        job: PrintRasterJob,
        paperConfig: LabelPaperConfig,
        onProgress: @escaping (String, Double) -> Void
    ) async -> PrintOutcome {
        guard !isPrinting else {
            return .failed("正在列印中，請勿重複送出。")
        }

        guard bluetoothState == .poweredOn else {
            return .failed("藍牙尚未開啟，請先開啟 iPhone 藍牙。")
        }

        if !connectionState.isConnected {
            if let savedID = settings.savedPrinterUUID {
                onProgress("正在連線印表機…", 0.02)
                do {
                    try await connectToPeripheral(uuid: savedID, displayName: settings.savedPrinterName ?? "NIIMBOT B1 / B21 Pro")
                } catch {
                    return .failed(error.localizedDescription)
                }
            } else {
                return .failed("尚未連線 NIIMBOT B1 Pro / B21 Pro，請先選擇印表機。")
            }
        }

        guard let connectedInfo = connectionState.connectedPrinter,
              SupportedProModel.from(modelId: connectedInfo.modelId) != nil else {
            return .failed("僅支援 NIIMBOT B1 Pro / B21 Pro（300 dpi）。")
        }

        isPrinting = true
        defer { isPrinting = false }

        maxRowSeenDuringPage = nil
        printErrorDuringJob = nil
        var committedToPrinter = false

        do {
            // Pre-flight check via B1 Pro heartbeat (lid & paper).
            onProgress("檢查紙張與上蓋狀態…", 0.04)
            if let hb = await refreshHeartbeat() {
                if !hb.lidClosed {
                    return .failed("印表機上蓋未關緊，請蓋好上蓋後再印。")
                }
                if !hb.paperInserted {
                    return .failed("偵測不到紙張，請確認已裝入相片紙或標籤貼紙。")
                }
            }

            // 1. SetLabelType (0x23 -> 0x33) & SetDensity (0x21 -> 0x31) per upstream D110MV4PrintTask
            onProgress("設定紙張類型與濃度…", 0.06)
            _ = try await sendAndWait(
                NiimbotProtocolCodec.setLabelTypePacket(paperConfig.labelType),
                timeoutSeconds: 1.5
            )

            _ = try await sendAndWait(
                NiimbotProtocolCodec.setDensityPacket(paperConfig.clampedDensity),
                timeoutSeconds: 1.5
            )

            // 3. PrintStart 9b v4 (0x01 -> 0x02)
            let pageColor: UInt8 = job.isGrayscale16 ? 3 : 0
            let speed: UInt8 = job.isGrayscale16 ? 0 : 1
            _ = try await sendAndWait(
                NiimbotProtocolCodec.printStartV4Packet(totalPages: 1, pageColor: pageColor, speed: speed),
                timeoutSeconds: 2.0
            )

            // 4. B1 Pro / B21 Pro v4 workaround: one-way PrintStatus + 30 ms settle
            try await sendPacket(WirePacket.standard(NiimbotProtocolCodec.printStatusPacket(oneWay: true)))
            try await Task.sleep(nanoseconds: 30_000_000)

            // 5. SetPageSize 13b v4 (0x13 -> 0x14)
            onProgress("設定版面尺寸 \(job.width)×\(job.height) px…", 0.10)
            _ = try await sendAndWait(
                NiimbotProtocolCodec.setPageSizeV4Packet(
                    rows: UInt16(job.height),
                    cols: UInt16(job.width),
                    copies: 1
                ),
                timeoutSeconds: 2.0
            )

            if connectedInfo.modelId == B1ProSpecs.b21ProModelId {
                try await Task.sleep(nanoseconds: 120_000_000)
            }

            // 6. Encode & stream image rows (model-specific flow control to prevent SRAM wraparound on B21 Pro)
            committedToPrinter = true
            let rowPackets: [WirePacket]
            switch job.payload {
            case .mono1Bit(let packedBits):
                rowPackets = NiimbotProtocolCodec.encodeMonoRows(
                    packedBits: packedBits,
                    width: job.width,
                    height: job.height
                )
            case .gray16(let levels):
                rowPackets = NiimbotProtocolCodec.encodeGray16Rows(
                    levels: levels,
                    width: job.width,
                    height: job.height
                )
            }

            if connectedInfo.modelId == B1ProSpecs.b21ProModelId {
                try await streamRowPacketsForB21Pro(rowPackets, isGrayscale16: job.isGrayscale16) { completedPackets, totalPackets in
                    let frac = 0.10 + 0.60 * Double(completedPackets) / Double(max(1, totalPackets))
                    let pct = Int((frac * 100).rounded())
                    onProgress("傳送影像資料 \(pct)%…", frac)
                }
            } else {
                try await streamRowPackets(rowPackets) { completedChunks, totalChunks in
                    let frac = 0.10 + 0.60 * Double(completedChunks) / Double(max(1, totalChunks))
                    let pct = Int((frac * 100).rounded())
                    onProgress("傳送影像資料 \(pct)%…", frac)
                }
            }

            if let err = printErrorDuringJob {
                return .failed(err.localizedDescriptionZh)
            }

            // 7. PageEnd (0xE3 -> 0xE4, 10s timeout per upstream spec)
            onProgress("等待印表機確認頁尾…", 0.72)
            _ = try await sendAndWait(NiimbotProtocolCodec.pageEndPacket(), timeoutSeconds: 10.0)

            if let maxRow = maxRowSeenDuringPage, Int(maxRow) < job.height - 1 {
                _ = try? await sendAndWait(NiimbotProtocolCodec.printEndPacket(), timeoutSeconds: 2.5)
                return .ambiguousResult("印表機僅回報收到 \(Int(maxRow) + 1)/\(job.height) 列資料，請確認是否已完整出紙。")
            }

            // 8. Poll PrintStatus (0xA3 -> 0xB3) until page >= 1
            onProgress("印表機列印中…", 0.78)
            let pollStart = Date()
            let pollTimeout: TimeInterval = 45.0
            var pageConfirmed = false

            while Date().timeIntervalSince(pollStart) < pollTimeout {
                if let err = printErrorDuringJob {
                    return .ambiguousResult("印表機回報異常（\(err.localizedDescriptionZh)），請確認是否已出紙。")
                }

                if let resp = try? await sendAndWait(NiimbotProtocolCodec.printStatusPacket(), timeoutSeconds: 1.0),
                   let status = NiimbotProtocolCodec.decodePrintStatus(fromB3Data: resp.data) {
                    if let codeRaw = status.errorCode, let code = NiimbotPrintErrorCode(rawValue: codeRaw) {
                        return .ambiguousResult("印表機回報異常（\(code.localizedDescriptionZh)），請確認是否已出紙。")
                    }
                    let frac = 0.78 + 0.18 * min(1.0, Double(status.printPercent) / 100.0)
                    onProgress("印表機列印中 \(status.printPercent)%…", frac)
                    if status.page >= 1 {
                        pageConfirmed = true
                        break
                    }
                }
                try await Task.sleep(nanoseconds: 180_000_000)
            }

            guard pageConfirmed else {
                _ = try? await sendAndWait(NiimbotProtocolCodec.printEndPacket(), timeoutSeconds: 2.0)
                return .ambiguousResult("等待出紙確認逾時，請確認是否已出紙，再決定是否重印。")
            }

            // 9. PrintEnd (0xF3 -> 0xF4) + trailing one-way heartbeat (per D110MV4PrintTask)
            onProgress("完成出紙收尾…", 0.98)
            _ = try await sendAndWait(NiimbotProtocolCodec.printEndPacket(), timeoutSeconds: 2.5)
            try? await sendPacket(.standard(NiimbotProtocolCodec.heartbeatPacket(type: 0x01, oneWay: true)))

            onProgress("已列印", 1.0)
            return .confirmedPrinted
        } catch let transportError as B1ProTransportError {
            if committedToPrinter {
                return .ambiguousResult("\(transportError.localizedDescription) 請確認是否已出紙，再決定是否重印。")
            }
            return .failed(transportError.localizedDescription)
        } catch {
            if committedToPrinter {
                return .ambiguousResult("送印過程中斷，請確認是否已出紙，再決定是否重印。")
            }
            return .failed(error.localizedDescription)
        }
    }

    // MARK: - Private Connection & BLE I/O Helpers

    private func ensureBluetoothPoweredOn(timeoutSeconds: TimeInterval) async throws {
        if bluetoothState == .poweredOn { return }
        if bluetoothState == .poweredOff {
            throw B1ProTransportError.bluetoothUnavailable("藍牙尚未開啟，請先開啟 iPhone 藍牙。")
        }
        if bluetoothState == .unauthorized {
            throw B1ProTransportError.bluetoothUnavailable("尚未授權藍牙權限，請至「設定」允許藍牙存取。")
        }
        if bluetoothState == .unsupported {
            throw B1ProTransportError.bluetoothUnavailable("此裝置不支援低功耗藍牙（BLE）。")
        }

        try await withTimeout(seconds: timeoutSeconds, label: "藍牙初始化") {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                if self.bluetoothState == .poweredOn {
                    continuation.resume()
                    return
                }
                self.powerOnWaiters.append(continuation)
            }
        } onTimeout: { [weak self] in
            guard let self else { return }
            let waiters = self.powerOnWaiters
            self.powerOnWaiters.removeAll()
            for waiter in waiters {
                waiter.resume(throwing: B1ProTransportError.timeout("藍牙初始化"))
            }
        }
    }

    private func connectToPeripheral(
        uuid: UUID,
        displayName: String,
        gattTimeoutSeconds: TimeInterval = 6.0,
        attemptID: UInt64? = nil
    ) async throws {
        let resolvedAttemptID: UInt64
        if let attemptID {
            resolvedAttemptID = attemptID
        } else {
            connectionAttemptID &+= 1
            resolvedAttemptID = connectionAttemptID
        }

        if activePeripheral?.identifier == uuid,
           activePeripheral?.state == .connected,
           activeCharacteristic != nil,
           connectionState.isConnected {
            return
        }

        // Cancel any prior peripheral/waiters cleanly before starting this attempt
        let previous = activePeripheral
        activePeripheral = nil
        activeCharacteristic = nil
        lastHeartbeat = nil
        lastRfidInfo = nil
        parser.reset()
        cancelAllWaiters(with: B1ProTransportError.disconnected("切換連線目標"))
        if let previous, previous.identifier != uuid {
            centralManager.cancelPeripheralConnection(previous)
        }

        guard resolvedAttemptID == connectionAttemptID else { return }
        connectionState = .connecting(displayName)

        let peripheral: CBPeripheral
        if let cached = peripheralsByID[uuid] {
            peripheral = cached
        } else if let retrieved = centralManager.retrievePeripherals(withIdentifiers: [uuid]).first {
            peripheralsByID[uuid] = retrieved
            peripheral = retrieved
        } else if let scanned = try await scanForSpecificPeripheral(uuid: uuid, timeoutSeconds: 4.5) {
            peripheral = scanned
        } else {
            throw B1ProTransportError.peripheralNotFound
        }

        guard resolvedAttemptID == connectionAttemptID else { return }

        activePeripheral = peripheral
        peripheral.delegate = self

        try await withTimeout(seconds: gattTimeoutSeconds, label: "GATT 連線") {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                self.connectContinuation = continuation
                self.centralManager.connect(peripheral, options: nil)
            }
        } onTimeout: { [weak self, weak peripheral] in
            guard let self else { return }
            if let cont = self.connectContinuation {
                self.connectContinuation = nil
                cont.resume(throwing: B1ProTransportError.timeout("GATT 連線"))
            }
            if let peripheral, self.activePeripheral?.identifier == peripheral.identifier {
                self.activePeripheral = nil
                self.centralManager.cancelPeripheralConnection(peripheral)
            }
        }

        guard resolvedAttemptID == connectionAttemptID else { return }

        guard activeCharacteristic != nil else {
            throw B1ProTransportError.serviceOrCharacteristicMissing
        }

        // Send initial Connect handshake packet (`03 55 55 C1 01 01 C1 AA AA`) + 200ms settle
        try await sendPacket(.standard(NiimbotProtocolCodec.connectPacket()))
        try await Task.sleep(nanoseconds: 200_000_000)

        guard resolvedAttemptID == connectionAttemptID else { return }

        // Identify protocol version (`0xA5` -> `0xB5`) & strict Pro model ID (`0x40[08]` -> `0x48`)
        var protocolVersion: Int?
        if let statusPkt = try? await sendAndWait(NiimbotProtocolCodec.printerStatusDataPacket(), timeoutSeconds: 1.2) {
            protocolVersion = NiimbotProtocolCodec.decodeProtocolVersion(fromB5Data: statusPkt.data)
        }

        guard resolvedAttemptID == connectionAttemptID else { return }

        let modelPkt = try await sendAndWait(NiimbotProtocolCodec.printerModelIdPacket(), timeoutSeconds: 1.5)
        guard resolvedAttemptID == connectionAttemptID else { return }

        let decodedModelId = NiimbotProtocolCodec.decodeModelId(from48Data: modelPkt.data)

        guard let modelId = decodedModelId,
              SupportedProModel.from(modelId: modelId) != nil else {
            disconnect()
            throw B1ProTransportError.unsupportedModel(decodedModelId)
        }

        let resolvedName = peripheral.name ?? displayName
        settings.rememberPrinter(uuid: peripheral.identifier, name: resolvedName)
        connectionState = .connected(
            ConnectedB1Pro(
                peripheralID: peripheral.identifier,
                name: resolvedName,
                modelId: modelId,
                protocolVersion: protocolVersion
            )
        )

        _ = await refreshHeartbeat()
        _ = await refreshRfidInfo()
    }

    private func scanForSpecificPeripheral(uuid: UUID, timeoutSeconds: TimeInterval) async throws -> CBPeripheral? {
        centralManager.scanForPeripherals(withServices: nil, options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
        defer { centralManager.stopScan() }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while Date() < deadline {
            if let found = peripheralsByID[uuid] {
                return found
            }
            try await Task.sleep(nanoseconds: 150_000_000)
        }
        return peripheralsByID[uuid]
    }

    private func sendAndWait(_ packet: NiimbotPacket, timeoutSeconds: TimeInterval) async throws -> NiimbotIncomingPacket {
        let expected = packet.expectedResponses.isEmpty ? nil : Set(packet.expectedResponses)
        let waiterID = UUID()

        return try await withTimeout(seconds: timeoutSeconds, label: String(format: "0x%02X", packet.command)) { [weak self] in
            guard let self else { throw B1ProTransportError.disconnected("連線已釋放") }
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<NiimbotIncomingPacket, Error>) in
                self.packetWaiters.append((id: waiterID, expected: expected, continuation: continuation))
                Task { @MainActor in
                    do {
                        try await self.sendPacket(.standard(packet))
                    } catch {
                        if let idx = self.packetWaiters.firstIndex(where: { $0.id == waiterID }) {
                            let removed = self.packetWaiters.remove(at: idx)
                            removed.continuation.resume(throwing: error)
                        }
                    }
                }
            }
        } onTimeout: { [weak self] in
            if let self, let idx = self.packetWaiters.firstIndex(where: { $0.id == waiterID }) {
                let removed = self.packetWaiters.remove(at: idx)
                removed.continuation.resume(throwing: B1ProTransportError.timeout(String(format: "0x%02X", packet.command)))
            }
        }
    }

    private func streamRowPackets(
        _ packets: [WirePacket],
        onProgress: (Int, Int) -> Void
    ) async throws {
        guard let peripheral = activePeripheral,
              peripheral.state == .connected,
              let characteristic = activeCharacteristic else {
            throw B1ProTransportError.disconnected("印表機未連線")
        }

        let maxLen = max(20, peripheral.maximumWriteValueLength(for: .withoutResponse))
        let chunks = NiimbotProtocolCodec.packRowStreamForBLE(packets, maxChunkLength: maxLen)
        let totalChunks = chunks.count
        guard totalChunks > 0 else { return }

        for (index, chunk) in chunks.enumerated() {
            if printErrorDuringJob != nil {
                return
            }

            try await waitUntilReadyToWrite(peripheral: peripheral)

            guard peripheral.state == .connected else {
                throw B1ProTransportError.disconnected("寫入期間連線中斷")
            }

            peripheral.writeValue(chunk, for: characteristic, type: .withoutResponse)
            try await Task.sleep(nanoseconds: rowStreamPaceNanoseconds)

            if index % 8 == 0 || index == totalChunks - 1 {
                onProgress(index + 1, totalChunks)
            }
        }
    }

    private func streamRowPacketsForB21Pro(
        _ packets: [WirePacket],
        isGrayscale16: Bool,
        onProgress: (Int, Int) -> Void
    ) async throws {
        guard let peripheral = activePeripheral,
              peripheral.state == .connected,
              let characteristic = activeCharacteristic else {
            throw B1ProTransportError.disconnected("印表機未連線")
        }

        let totalPackets = packets.count
        guard totalPackets > 0 else { return }

        let maxLen = max(20, peripheral.maximumWriteValueLength(for: .withoutResponse))
        let packetPaceNs: UInt64 = isGrayscale16 ? 14_000_000 : 6_000_000
        let maxLeadRows = 140

        for (index, packet) in packets.enumerated() {
            if printErrorDuringJob != nil {
                return
            }

            // Closed-loop backpressure against unsolicited 0xD3 row progress so B21 Pro's SRAM ring buffer never wraps.
            if let packetRow = rowIndex(from: packet),
               let printedRow = maxRowSeenDuringPage,
               packetRow - Int(printedRow) > maxLeadRows {
                let waitDeadline = Date().addingTimeInterval(1.5)
                while Date() < waitDeadline {
                    if printErrorDuringJob != nil {
                        return
                    }
                    guard peripheral.state == .connected else {
                        throw B1ProTransportError.disconnected("寫入期間連線中斷")
                    }
                    if let latestPrintedRow = maxRowSeenDuringPage,
                       packetRow - Int(latestPrintedRow) <= maxLeadRows {
                        break
                    }
                    try await Task.sleep(nanoseconds: 20_000_000)
                }
            }

            let chunks = NiimbotProtocolCodec.chunkForBLE(packet.toBytes(), maxChunkLength: maxLen)
            for (chunkIndex, chunk) in chunks.enumerated() {
                try await waitUntilReadyToWrite(peripheral: peripheral)

                guard peripheral.state == .connected else {
                    throw B1ProTransportError.disconnected("寫入期間連線中斷")
                }

                peripheral.writeValue(chunk, for: characteristic, type: .withoutResponse)
                if chunkIndex < chunks.count - 1 {
                    try await Task.sleep(nanoseconds: 2_000_000)
                }
            }

            try await Task.sleep(nanoseconds: packetPaceNs)

            if index % 8 == 0 || index == totalPackets - 1 {
                onProgress(index + 1, totalPackets)
            }
        }
    }

    private func rowIndex(from packet: WirePacket) -> Int? {
        switch packet {
        case .extended16(let pkt):
            guard pkt.command == NiimbotRequestCommand.printBitmapRowGray.rawValue,
                  pkt.data.count >= 3 else {
                return nil
            }
            return (Int(pkt.data[1]) << 8) | Int(pkt.data[2])
        case .standard(let pkt):
            guard (pkt.command == NiimbotRequestCommand.printEmptyRow.rawValue ||
                   pkt.command == NiimbotRequestCommand.printBitmapRow.rawValue),
                  pkt.data.count >= 2 else {
                return nil
            }
            return (Int(pkt.data[0]) << 8) | Int(pkt.data[1])
        }
    }

    private func sendPacket(_ packet: WirePacket) async throws {
        guard let peripheral = activePeripheral,
              peripheral.state == .connected,
              let characteristic = activeCharacteristic else {
            throw B1ProTransportError.disconnected("印表機未連線")
        }

        let maxLen = max(20, peripheral.maximumWriteValueLength(for: .withoutResponse))
        let chunks = NiimbotProtocolCodec.chunkForBLE(packet.toBytes(), maxChunkLength: maxLen)

        for chunk in chunks {
            try await waitUntilReadyToWrite(peripheral: peripheral)

            guard peripheral.state == .connected else {
                throw B1ProTransportError.disconnected("寫入期間連線中斷")
            }

            peripheral.writeValue(chunk, for: characteristic, type: .withoutResponse)
            try await Task.sleep(nanoseconds: writePaceNanoseconds)
        }
    }

    private func waitUntilReadyToWrite(peripheral: CBPeripheral, timeoutSeconds: TimeInterval = 8.0) async throws {
        while !peripheral.canSendWriteWithoutResponse {
            guard peripheral.state == .connected else {
                throw B1ProTransportError.disconnected("寫入期間連線中斷")
            }

            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                // Re-check synchronously on @MainActor before parking so a ready transition cannot be missed.
                if peripheral.canSendWriteWithoutResponse {
                    continuation.resume()
                    return
                }
                guard peripheral.state == .connected else {
                    continuation.resume(throwing: B1ProTransportError.disconnected("寫入期間連線中斷"))
                    return
                }

                self.readyToWriteTimeoutTask?.cancel()
                self.readyToWriteContinuation = continuation
                self.readyToWriteTimeoutTask = Task { @MainActor [weak self, weak peripheral] in
                    let deadline = Date().addingTimeInterval(timeoutSeconds)
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 25_000_000)
                        guard !Task.isCancelled, let self else { return }
                        guard self.readyToWriteContinuation != nil else { return }

                        if let peripheral {
                            if peripheral.state != .connected {
                                if let cont = self.readyToWriteContinuation {
                                    self.readyToWriteContinuation = nil
                                    cont.resume(throwing: B1ProTransportError.disconnected("寫入期間連線中斷"))
                                }
                                return
                            }
                            if peripheral.canSendWriteWithoutResponse {
                                if let cont = self.readyToWriteContinuation {
                                    self.readyToWriteContinuation = nil
                                    cont.resume()
                                }
                                return
                            }
                        }

                        if Date() >= deadline {
                            if let cont = self.readyToWriteContinuation {
                                self.readyToWriteContinuation = nil
                                cont.resume(throwing: B1ProTransportError.timeout("BLE 寫入緩衝逾時"))
                            }
                            return
                        }
                    }
                }
            }

            readyToWriteTimeoutTask?.cancel()
            readyToWriteTimeoutTask = nil
        }
    }

    private func handlePeripheralReadyToWrite(_ peripheral: CBPeripheral) {
        guard activePeripheral?.identifier == peripheral.identifier else { return }
        readyToWriteTimeoutTask?.cancel()
        readyToWriteTimeoutTask = nil
        if let cont = readyToWriteContinuation {
            readyToWriteContinuation = nil
            cont.resume()
        }
    }

    private func withTimeout<T>(
        seconds: TimeInterval,
        label: String,
        operation: @escaping () async throws -> T,
        onTimeout: (() -> Void)? = nil
    ) async throws -> T {
        try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask {
                try await operation()
            }
            group.addTask {
                try await Task.sleep(nanoseconds: UInt64(max(0.1, seconds) * 1_000_000_000))
                await MainActor.run {
                    onTimeout?()
                }
                throw B1ProTransportError.timeout(label)
            }

            guard let result = try await group.next() else {
                throw B1ProTransportError.timeout(label)
            }
            group.cancelAll()
            return result
        }
    }

    private func cancelAllWaiters(with error: Error) {
        if let cont = connectContinuation {
            connectContinuation = nil
            cont.resume(throwing: error)
        }
        readyToWriteTimeoutTask?.cancel()
        readyToWriteTimeoutTask = nil
        if let cont = readyToWriteContinuation {
            readyToWriteContinuation = nil
            cont.resume(throwing: error)
        }
        let waiters = packetWaiters
        packetWaiters.removeAll()
        for waiter in waiters {
            waiter.continuation.resume(throwing: error)
        }
        let powerWaiters = powerOnWaiters
        powerOnWaiters.removeAll()
        for waiter in powerWaiters {
            waiter.resume(throwing: error)
        }
    }
}

// MARK: - CBCentralManagerDelegate

extension B1ProBluetoothTransport: CBCentralManagerDelegate {
    public nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            self.bluetoothState = central.state
            switch central.state {
            case .poweredOn:
                let waiters = self.powerOnWaiters
                self.powerOnWaiters.removeAll()
                waiters.forEach { $0.resume() }
                await self.reconnectSavedPrinterIfAvailable()
            case .poweredOff:
                self.isScanning = false
                self.cancelAllWaiters(with: B1ProTransportError.bluetoothUnavailable("藍牙已關閉"))
                if self.connectionState.isConnected {
                    self.connectionState = .disconnected
                }
            case .unauthorized:
                self.isScanning = false
                self.cancelAllWaiters(with: B1ProTransportError.bluetoothUnavailable("藍牙權限未授權"))
            default:
                break
            }
        }
    }

    public nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let localName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? ""
        Task { @MainActor in
            self.peripheralsByID[peripheral.identifier] = peripheral
            let matchesPro = B1ProSpecs.matchesSupportedAdvertisedName(localName)
            guard self.showAllBluetoothDevices || matchesPro else { return }

            let entry = DiscoveredPrinter(
                id: peripheral.identifier,
                name: localName,
                rssi: RSSI.intValue
            )
            if let existingIdx = self.discoveredDevices.firstIndex(where: { $0.id == entry.id }) {
                self.discoveredDevices[existingIdx] = entry
            } else {
                self.discoveredDevices.append(entry)
                self.discoveredDevices.sort { $0.rssi > $1.rssi }
            }
        }
    }

    public nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            guard self.activePeripheral?.identifier == peripheral.identifier else { return }
            peripheral.discoverServices([self.serviceUUID])
        }
    }

    public nonisolated func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            guard self.activePeripheral?.identifier == peripheral.identifier else { return }
            let message = error?.localizedDescription ?? "藍牙連線失敗"
            if let cont = self.connectContinuation {
                self.connectContinuation = nil
                cont.resume(throwing: B1ProTransportError.disconnected(message))
            }
            self.connectionState = .failed(message)
        }
    }

    public nonisolated func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        Task { @MainActor in
            guard self.activePeripheral?.identifier == peripheral.identifier else { return }
            self.activePeripheral = nil
            self.activeCharacteristic = nil
            self.lastHeartbeat = nil
            self.lastRfidInfo = nil
            self.parser.reset()
            let detail = error?.localizedDescription ?? "印表機已離線"
            self.cancelAllWaiters(with: B1ProTransportError.disconnected(detail))
            self.connectionState = .disconnected
        }
    }
}

// MARK: - CBPeripheralDelegate

extension B1ProBluetoothTransport: CBPeripheralDelegate {
    public nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            guard self.activePeripheral?.identifier == peripheral.identifier else { return }
            if let error {
                self.connectContinuation?.resume(throwing: error)
                self.connectContinuation = nil
                return
            }
            guard let service = peripheral.services?.first(where: { $0.uuid == self.serviceUUID }) else {
                self.connectContinuation?.resume(throwing: B1ProTransportError.serviceOrCharacteristicMissing)
                self.connectContinuation = nil
                return
            }
            peripheral.discoverCharacteristics([self.characteristicUUID], for: service)
        }
    }

    public nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        Task { @MainActor in
            guard self.activePeripheral?.identifier == peripheral.identifier else { return }
            if let error {
                self.connectContinuation?.resume(throwing: error)
                self.connectContinuation = nil
                return
            }
            guard let char = service.characteristics?.first(where: { $0.uuid == self.characteristicUUID }) else {
                self.connectContinuation?.resume(throwing: B1ProTransportError.serviceOrCharacteristicMissing)
                self.connectContinuation = nil
                return
            }
            self.activeCharacteristic = char
            peripheral.setNotifyValue(true, for: char)
        }
    }

    public nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        Task { @MainActor in
            guard self.activePeripheral?.identifier == peripheral.identifier else { return }
            if let error {
                self.connectContinuation?.resume(throwing: error)
                self.connectContinuation = nil
                return
            }
            if characteristic.isNotifying {
                self.connectContinuation?.resume()
                self.connectContinuation = nil
            }
        }
    }

    public nonisolated func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        Task { @MainActor in
            self.handlePeripheralReadyToWrite(peripheral)
        }
    }

    public nonisolated func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, let value = characteristic.value else { return }
        Task { @MainActor in
            guard self.activePeripheral?.identifier == peripheral.identifier else { return }
            let frames = self.parser.append(value)
            for frame in frames {
                // Track unsolicited row counter (0xD3)
                if frame.command == NiimbotResponseCommand.printerCheckLine.rawValue,
                   let row = NiimbotProtocolCodec.decodeRowCounter(fromD3Data: frame.data) {
                    if let currentMax = self.maxRowSeenDuringPage {
                        self.maxRowSeenDuringPage = max(currentMax, row)
                    } else {
                        self.maxRowSeenDuringPage = row
                    }
                }

                // Track unsolicited print error (0xDB)
                if frame.command == NiimbotResponseCommand.printError.rawValue,
                   let rawCode = frame.data.first,
                   let errorCode = NiimbotPrintErrorCode(rawValue: rawCode) {
                    self.printErrorDuringJob = errorCode
                }

                // Match first pending waiter
                if let matchIdx = self.packetWaiters.firstIndex(where: { waiter in
                    guard let expected = waiter.expected else { return true }
                    return expected.contains(frame.command)
                }) {
                    let matched = self.packetWaiters.remove(at: matchIdx)
                    matched.continuation.resume(returning: frame)
                }
            }
        }
    }
}
