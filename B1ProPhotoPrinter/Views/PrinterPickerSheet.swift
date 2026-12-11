import CoreBluetooth
import SwiftUI

struct PrinterPickerSheet: View {
    @ObservedObject var settings: AppSettingsStore
    @ObservedObject var transport: B1ProBluetoothTransport
    @Environment(\.dismiss) private var dismiss

    @State private var testPrintProgress: Double = 0.0
    @State private var testPrintStatusText: String = ""
    @State private var testPrintOutcome: PrintOutcome?

    var body: some View {
        NavigationStack {
            List {
                bluetoothWarningSection
                connectedPrinterSection
                testPrintSection
                rememberedPrinterSection
                scannerSection
            }
            .navigationTitle("藍牙印表機連線")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("完成") {
                        dismiss()
                    }
                }
            }
            .onAppear {
                if transport.bluetoothState == .poweredOn,
                   !transport.connectionState.isConnected,
                   !transport.isScanning {
                    transport.startScanning()
                }
            }
            .onDisappear {
                if transport.isScanning {
                    transport.stopScanning()
                }
            }
        }
    }

    @ViewBuilder
    private var bluetoothWarningSection: some View {
        switch transport.bluetoothState {
        case .poweredOff:
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("藍牙尚未開啟")
                            .font(.headline)
                        Text("請開啟 iPhone 藍牙，並確認 NIIMBOT B1 Pro / B21 Pro 已開機。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "bolt.horizontal.circle.fill")
                        .foregroundStyle(.orange)
                }
            }
        case .unauthorized:
            Section {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("尚未授權藍牙權限")
                            .font(.headline)
                        Text("請前往 iOS「設定」→「藍牙灰階照片標籤機」允許藍牙權限。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "hand.raised.fill")
                        .foregroundStyle(.red)
                }
            }
        case .unsupported:
            Section {
                Label("此裝置不支援低功耗藍牙（BLE）。", systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
            }
        default:
            EmptyView()
        }
    }

    @ViewBuilder
    private var connectedPrinterSection: some View {
        Section("連線狀態") {
            switch transport.connectionState {
            case .connected(let printer):
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 10, height: 10)
                        Text(printer.name)
                            .font(.headline)
                        Spacer()
                        Text("ID \(printer.modelId)")
                            .font(.caption.monospacedDigit())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.15), in: Capsule())
                            .foregroundStyle(.green)
                    }

                    let modelDisplay = printer.supportedModel?.displayName ?? "NIIMBOT Pro"
                    if let proto = printer.protocolVersion {
                        Text("已驗證 \(modelDisplay)（300 dpi · 協定 v\(proto)）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("已驗證 \(modelDisplay)（300 dpi）")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let hb = transport.lastHeartbeat {
                        HStack(spacing: 10) {
                            Label("\(hb.chargePercent)%", systemImage: batteryIconName(hb.chargePercent))
                                .font(.caption.weight(.medium).monospacedDigit())
                                .foregroundStyle(hb.chargePercent <= 15 ? .red : .primary)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)

                            Label(
                                hb.lidClosed ? "上蓋已關" : "上蓋未關",
                                systemImage: hb.lidClosed ? "checkmark.shield" : "exclamationmark.triangle.fill"
                            )
                            .font(.caption.weight(.medium))
                            .foregroundStyle(hb.lidClosed ? Color.secondary : Color.orange)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)

                            Label(
                                hb.paperInserted ? "有紙" : "缺紙",
                                systemImage: hb.paperInserted ? "doc.fill" : "doc.badge.ellipsis"
                            )
                            .font(.caption.weight(.medium))
                            .foregroundStyle(hb.paperInserted ? Color.secondary : Color.red)
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        }
                    } else {
                        Text("尚未取得電量與紙張感測狀態")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }

                    if let rfid = transport.lastRfidInfo {
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Label(rfidLabelTypeName(rfid.consumablesType), systemImage: "wave.3.right")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                    .minimumScaleFactor(0.8)

                                Spacer(minLength: 4)

                                if settings.paperConfig.autoApplyRfidLabelType,
                                   settings.paperConfig.labelType.rawValue == rfid.consumablesType {
                                    Text("已自動套用")
                                        .font(.caption2.weight(.semibold))
                                        .foregroundStyle(.green)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.green.opacity(0.14), in: Capsule())
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }

                            HStack(spacing: 10) {
                                if let total = rfid.capacity ?? (rfid.printLimit > 0 ? rfid.printLimit : nil) {
                                    Text("已印 \(rfid.usedPaper) / \(total) 張")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                } else {
                                    Text("已印 \(rfid.usedPaper) 張")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }

                                if !rfid.barcode.isEmpty {
                                    Spacer(minLength: 4)
                                    Text("條碼：\(rfid.barcode)")
                                        .font(.caption2.monospaced())
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                        }
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(Color(.tertiarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 8))
                    }

                    HStack(spacing: 10) {
                        Button("重新讀取狀態") {
                            Task {
                                _ = await transport.refreshHeartbeat()
                                _ = await transport.refreshRfidInfo()
                            }
                        }
                        .buttonStyle(.bordered)
                        .disabled(transport.isPrinting)

                        Spacer()

                        Button("中斷連線", role: .destructive) {
                            transport.disconnect()
                        }
                        .buttonStyle(.bordered)
                        .disabled(transport.isPrinting)
                    }
                    .padding(.top, 2)
                }
                .padding(.vertical, 4)

            case .connecting(let name):
                HStack(spacing: 10) {
                    ProgressView()
                    Text("正在連線 \(name) 並驗證 300 dpi Pro 機型…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button("取消") {
                        transport.disconnect()
                    }
                    .buttonStyle(.bordered)
                }

            case .failed(let message):
                VStack(alignment: .leading, spacing: 6) {
                    Label("連線失敗", systemImage: "xmark.octagon.fill")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.red)
                    Text(message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

            case .disconnected:
                Text("尚未連線 NIIMBOT B1 Pro / B21 Pro")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var testPrintSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    runTestPatternPrint()
                } label: {
                    HStack {
                        if transport.isPrinting {
                            ProgressView()
                                .padding(.trailing, 4)
                            let pct = Int((testPrintProgress * 100).rounded())
                            let label = testPrintStatusText.isEmpty
                                ? "正在列印測試圖 \(pct)%…"
                                : (testPrintStatusText.contains("%") ? testPrintStatusText : "\(testPrintStatusText) \(pct)%")
                            Text(label)
                                .monospacedDigit()
                        } else {
                            Image(systemName: "printer.dotmatrix.filled.and.paper")
                            Text("列印內建測試圖")
                        }
                        Spacer()
                        Text("\(settings.paperConfig.widthPx)×\(settings.paperConfig.heightPx)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isTestPrintDisabled)

                if transport.isPrinting {
                    ProgressView(value: testPrintProgress, total: 1.0)
                        .progressViewStyle(.linear)
                }

                if let outcome = testPrintOutcome {
                    testOutcomeBanner(outcome)
                }
            }
            .padding(.vertical, 4)
        } header: {
            Text("硬體連線與出紙測試")
        } footer: {
            Text("會依目前紙張設定（\(settings.paperConfig.summaryBadgeText)）產出灰階梯級、解析度線條與邊框對位測試圖。")
        }
    }

    @ViewBuilder
    private var rememberedPrinterSection: some View {
        if let savedID = settings.savedPrinterUUID {
            Section("記憶的印表機") {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Image(systemName: "star.fill")
                            .foregroundStyle(.yellow)
                        Text(settings.savedPrinterName ?? "NIIMBOT B1 / B21 Pro")
                            .font(.headline)
                        Spacer()
                        Text(String(savedID.uuidString.prefix(8)))
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 10) {
                        Button("優先重連") {
                            Task {
                                await transport.connectToSavedPrinter()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(isConnectingOrConnectedTo(savedID) || transport.isPrinting)

                        Button("忘記裝置", role: .destructive) {
                            if transport.connectionState.connectedPrinter?.peripheralID == savedID || isConnecting {
                                transport.disconnect()
                            }
                            settings.forgetSavedPrinter()
                        }
                        .buttonStyle(.bordered)
                        .disabled(transport.isPrinting)
                    }
                }
                .padding(.vertical, 4)
            }
        }
    }

    private var scannerSection: some View {
        Section {
            Toggle("顯示全部藍牙裝置", isOn: $transport.showAllBluetoothDevices)

            HStack {
                Button {
                    if transport.isScanning {
                        transport.stopScanning()
                    } else {
                        transport.startScanning()
                    }
                } label: {
                    Label(
                        transport.isScanning ? "停止掃描" : "掃描附近裝置",
                        systemImage: transport.isScanning ? "stop.circle" : "arrow.clockwise"
                    )
                }
                .disabled(transport.bluetoothState != .poweredOn || transport.isPrinting)

                Spacer()

                if transport.isScanning {
                    ProgressView()
                }
            }

            if transport.discoveredDevices.isEmpty {
                Text(
                    transport.isScanning
                    ? "正在搜尋附近的 B1 Pro / B21 Pro…"
                    : "尚未發現裝置，請確認印表機已開機並點擊「掃描附近裝置」。"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            } else {
                ForEach(transport.discoveredDevices) { device in
                    Button {
                        Task {
                            await transport.connect(to: device)
                        }
                    } label: {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(device.displayName)
                                    .foregroundStyle(.primary)
                                Text(String(device.id.uuidString.prefix(8)))
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if transport.connectionState.connectedPrinter?.peripheralID == device.id {
                                Text("已連線")
                                    .font(.caption)
                                    .foregroundStyle(.green)
                            } else {
                                Text("\(device.rssi) dBm")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .disabled(transport.isPrinting)
                }
            }
        } header: {
            Text("附近藍牙印表機")
        } footer: {
            Text("預設僅顯示名稱為 B1 或 B21 開頭的裝置，連線時會自動驗證 Model ID（B1 Pro: 4097 / B21 Pro: 785，300 dpi）。")
        }
    }

    @ViewBuilder
    private func testOutcomeBanner(_ outcome: PrintOutcome) -> some View {
        switch outcome {
        case .confirmedPrinted:
            HStack(spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                Text("已列印完成（測試圖）")
                    .font(.subheadline.weight(.medium))
            }
            .foregroundStyle(.green)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.green.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))

        case .ambiguousResult(let detail):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                Text(detail)
                    .font(.caption)
            }
            .foregroundStyle(.orange)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.orange.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))

        case .failed(let message):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "xmark.octagon.fill")
                Text(message)
                    .font(.caption)
            }
            .foregroundStyle(.red)
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.red.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
        }
    }

    private var isConnecting: Bool {
        if case .connecting = transport.connectionState { return true }
        return false
    }

    private var isTestPrintDisabled: Bool {
        if transport.isPrinting || isConnecting { return true }
        return !transport.connectionState.isConnected && settings.savedPrinterUUID == nil
    }

    private func isConnectingOrConnectedTo(_ uuid: UUID) -> Bool {
        if isConnecting { return true }
        return transport.connectionState.connectedPrinter?.peripheralID == uuid
    }

    private func batteryIconName(_ percent: Int) -> String {
        switch percent {
        case 76...100: return "battery.100"
        case 51...75: return "battery.75"
        case 26...50: return "battery.50"
        case 11...25: return "battery.25"
        default: return "battery.0"
        }
    }

    private func rfidLabelTypeName(_ raw: UInt8) -> String {
        if let known = NiimbotLabelType(rawValue: raw) {
            return "RFID：\(known.displayName) (\(raw))"
        }
        return "RFID：類型 \(raw)"
    }

    private func runTestPatternPrint() {
        testPrintOutcome = nil
        testPrintProgress = 0.0
        testPrintStatusText = "準備測試圖…"

        guard let testOutput = PhotoPrintProcessor.makeTestPattern(paperConfig: settings.paperConfig) else {
            testPrintOutcome = .failed("無法產生內建測試圖。")
            return
        }

        let config = settings.paperConfig
        Task {
            let outcome = await transport.printLabel(job: testOutput.job, paperConfig: config) { message, progress in
                testPrintStatusText = message
                testPrintProgress = progress
            }
            testPrintOutcome = outcome
        }
    }
}
