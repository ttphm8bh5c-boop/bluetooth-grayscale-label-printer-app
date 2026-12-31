import AppKit
import ImageIO
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

enum MacWorkspaceMode: String, CaseIterable, Identifiable {
    case memo
    case photo

    var id: String { rawValue }

    var label: String {
        switch self {
        case .memo: return "便條紙"
        case .photo: return "照片"
        }
    }

    var systemImage: String {
        switch self {
        case .memo: return "note.text"
        case .photo: return "photo"
        }
    }
}

enum MacAppActionNotification {
    static let switchToMemo = Notification.Name("MacAppSwitchToMemo")
    static let switchToPhoto = Notification.Name("MacAppSwitchToPhoto")
    static let openPhotoPanel = Notification.Name("MacAppOpenPhotoPanel")
    static let openPhotosLibrary = Notification.Name("MacAppOpenPhotosLibrary")
    static let pasteClipboardImage = Notification.Name("MacAppPasteClipboardImage")
    static let triggerPrint = Notification.Name("MacAppTriggerPrint")
    static let showPrinterSettings = Notification.Name("MacAppShowPrinterSettings")
    static let showPaperSettings = Notification.Name("MacAppShowPaperSettings")
}

struct MacMainView: View {
    static let appVersion = "1.3.0"

    @ObservedObject var settings: AppSettingsStore
    @ObservedObject var transport: B1ProBluetoothTransport

    @State private var workspaceMode: MacWorkspaceMode = .memo
    @State private var memo = MemoNoteContent(
        title: "今日便條",
        body: "- 確認門診排程與文件\n- 補印備忘標籤貼紙\n- 下班前整理桌面",
        showTimestamp: true,
        style: .checklist,
        fontSize: .medium,
        alignment: .leading
    )
    @State private var memoDidTruncate: Bool = false

    @State private var sourceCGImage: CGImage?
    @State private var crop = CropTransform()
    @State private var toneLevel: ToneLevel = .standard
    @State private var invertColors: Bool = false
    @State private var photoCaption: String = ""

    @State private var cachedStage: PreparedLuminanceStage?
    @State private var cachedStageKey: StageCacheKey?
    @State private var processedOutput: ProcessedPrintOutput?
    @State private var isRendering: Bool = false
    @State private var renderTask: Task<Void, Never>?

    @State private var liveDragOffset: CGSize = .zero
    @State private var isDropTargeted: Bool = false
    @State private var errorMessage: String?

    @State private var selectedPhotoItem: PhotosPickerItem?
    @State private var showPhotosPickerSheet: Bool = false
    @State private var isLoadingPhoto: Bool = false

    @State private var showPrinterPicker: Bool = false
    @State private var showPaperSettings: Bool = false

    @State private var printProgress: Double = 0.0
    @State private var printStatusText: String = ""
    @State private var printOutcome: PrintOutcome?
    @State private var showPrintSentAlert: Bool = false
    @State private var cooldownRemainingSeconds: Int = 0
    @State private var cooldownTask: Task<Void, Never>?

    private struct StageCacheKey: Equatable {
        let mode: MacWorkspaceMode
        let imageIdentity: ObjectIdentifier?
        let memoHash: Int
        let widthPx: Int
        let heightPx: Int
        let crop: CropTransform
        let antiMoireEnabled: Bool
    }

    var body: some View {
        HStack(spacing: 0) {
            leftPreviewColumn
                .frame(minWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
                .background(Color(nsColor: .windowBackgroundColor))

            Divider()

            rightControlsColumn
                .frame(width: 440)
                .frame(maxHeight: .infinity)
                .background(Color(nsColor: .underPageBackgroundColor))
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $isDropTargeted) { providers in
            handleDrop(providers: providers)
        }
        .onAppear {
            scheduleRender(immediate: true)
        }
        .onChange(of: workspaceMode) { _ in
            printOutcome = nil
            errorMessage = nil
            scheduleRender(immediate: true)
        }
        .onChange(of: memo) { _ in
            if workspaceMode == .memo {
                scheduleRender(immediate: false)
            }
        }
        .onChange(of: settings.paperConfig) { _ in
            scheduleRender(immediate: true)
        }
        .onChange(of: toneLevel) { _ in
            scheduleRender(immediate: true)
        }
        .onChange(of: invertColors) { _ in
            scheduleRender(immediate: true)
        }
        .onChange(of: photoCaption) { _ in
            if workspaceMode == .photo && sourceCGImage != nil {
                scheduleRender(immediate: true)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: MacAppActionNotification.switchToMemo)) { _ in
            workspaceMode = .memo
        }
        .onReceive(NotificationCenter.default.publisher(for: MacAppActionNotification.switchToPhoto)) { _ in
            workspaceMode = .photo
        }
        .onReceive(NotificationCenter.default.publisher(for: MacAppActionNotification.openPhotoPanel)) { _ in
            openPhotoFilePanel()
        }
        .onReceive(NotificationCenter.default.publisher(for: MacAppActionNotification.openPhotosLibrary)) { _ in
            if #available(macOS 14.0, *) {
                showPhotosPickerSheet = true
            } else {
                workspaceMode = .photo
            }
        }
        .onChange(of: selectedPhotoItem) { newItem in
            guard let item = newItem else { return }
            loadPhotoFromLibrary(item)
        }
        .applyMacPhotosPickerSheet(isPresented: $showPhotosPickerSheet, selection: $selectedPhotoItem)
        .onReceive(NotificationCenter.default.publisher(for: MacAppActionNotification.pasteClipboardImage)) { _ in
            pasteImageFromClipboard()
        }
        .onReceive(NotificationCenter.default.publisher(for: MacAppActionNotification.triggerPrint)) { _ in
            handlePrintButtonTap()
        }
        .onReceive(NotificationCenter.default.publisher(for: MacAppActionNotification.showPrinterSettings)) { _ in
            showPrinterPicker = true
        }
        .onReceive(NotificationCenter.default.publisher(for: MacAppActionNotification.showPaperSettings)) { _ in
            showPaperSettings = true
        }
        .sheet(isPresented: $showPrinterPicker) {
            MacPrinterPickerSheet(settings: settings, transport: transport)
        }
        .sheet(isPresented: $showPaperSettings) {
            MacPaperSettingsSheet(settings: settings)
        }
        .alert("已經送出列印任務", isPresented: $showPrintSentAlert) {
            Button("好", role: .cancel) {}
        } message: {
            Text("印表機已完成該張便條／照片出紙。為避免連續誤觸重複列印，列印按鈕將冷卻 15 秒。")
        }
    }

    // MARK: - Left Preview Column

    private var leftPreviewColumn: some View {
        VStack(spacing: 12) {
            HStack(spacing: 8) {
                Button {
                    showPrinterPicker = true
                } label: {
                    printerPillContent
                }
                .buttonStyle(.plain)

                Spacer(minLength: 6)

                Button {
                    showPaperSettings = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "doc.plaintext")
                            .font(.caption.weight(.semibold))
                        Text(settings.paperConfig.summaryBadgeText)
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
                    .overlay(
                        Capsule()
                            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.7)
                    )
                }
                .buttonStyle(.plain)
                .disabled(transport.isPrinting)
            }
            .padding(.horizontal, 18)
            .padding(.top, 14)

            if workspaceMode == .photo && sourceCGImage == nil {
                photoEmptyStage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 18)
            } else {
                previewCardStage
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, 20)
                    .padding(.bottom, 14)
            }
        }
    }

    @ViewBuilder
    private var printerPillContent: some View {
        switch transport.connectionState {
        case .connected(let connected):
            HStack(spacing: 6) {
                Circle()
                    .fill(Color.green)
                    .frame(width: 8, height: 8)
                if let hb = transport.lastHeartbeat {
                    Text("\(connected.shortModelName) · \(hb.chargePercent)%")
                        .font(.caption.weight(.semibold).monospacedDigit())
                    if !hb.lidClosed {
                        statusWarningChip("上蓋未關", color: .orange)
                    } else if !hb.paperInserted {
                        statusWarningChip("缺紙", color: .red)
                    }
                } else {
                    Text("\(connected.shortModelName) · 已連線")
                        .font(.caption.weight(.semibold))
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.green.opacity(0.55), lineWidth: 0.9)
            )

        case .connecting:
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.mini)
                Text("連線中…")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor), in: Capsule())

        case .failed:
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Text("連線印表機")
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.orange.opacity(0.6), lineWidth: 0.9)
            )

        case .disconnected:
            HStack(spacing: 6) {
                Image(systemName: "printer")
                    .font(.caption.weight(.semibold))
                Text("連線印表機")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(Color.accentColor)
            .padding(.horizontal, 11)
            .padding(.vertical, 6)
            .background(Color(nsColor: .controlBackgroundColor), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.accentColor.opacity(0.4), lineWidth: 0.8)
            )
        }
    }

    private func statusWarningChip(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.weight(.bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6)
            .padding(.vertical, 2)
            .background(color, in: Capsule())
    }

    private var previewCardStage: some View {
        let previewWidth = processedOutput?.widthPx ?? settings.paperConfig.widthPx
        let previewHeight = processedOutput?.heightPx ?? settings.paperConfig.heightPx
        let aspectRatio = CGFloat(previewWidth) / CGFloat(max(1, previewHeight))

        return VStack(spacing: 10) {
            GeometryReader { proxy in
                let cardSize = fittedCardSize(in: proxy.size, aspectRatio: aspectRatio)

                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white)
                        .shadow(color: .black.opacity(0.14), radius: 12, x: 0, y: 4)

                    if let output = processedOutput {
                        Image(decorative: output.previewCGImage, scale: 1.0, orientation: .up)
                            .resizable()
                            .interpolation(.none)
                            .scaledToFill()
                            .frame(width: cardSize.width, height: cardSize.height)
                            .offset(workspaceMode == .photo ? liveDragOffset : .zero)
                            .clipped()
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                    } else {
                        ProgressView()
                    }

                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.black.opacity(0.12), lineWidth: 1)

                    if isRendering {
                        VStack {
                            HStack {
                                Spacer()
                                ProgressView()
                                    .controlSize(.small)
                                    .padding(6)
                                    .background(.regularMaterial, in: Circle())
                            }
                            Spacer()
                        }
                        .padding(8)
                    }
                }
                .frame(width: cardSize.width, height: cardSize.height)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture()
                        .onChanged { value in
                            guard workspaceMode == .photo, !transport.isPrinting else { return }
                            liveDragOffset = value.translation
                        }
                        .onEnded { value in
                            guard workspaceMode == .photo, !transport.isPrinting else {
                                liveDragOffset = .zero
                                return
                            }
                            let dx = Double(value.translation.width / max(1, cardSize.width))
                            let dy = Double(value.translation.height / max(1, cardSize.height))
                            crop.offsetX = min(max(crop.offsetX + dx, -1.5), 1.5)
                            crop.offsetY = min(max(crop.offsetY + dy, -1.5), 1.5)
                            liveDragOffset = .zero
                            scheduleRender(immediate: true)
                        }
                )
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }

            HStack(spacing: 8) {
                Text("\(previewWidth) × \(previewHeight) px · 300 dpi")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)

                if workspaceMode == .memo && memoDidTruncate {
                    Label("文字超出紙張高度，已截斷尾端", systemImage: "exclamationmark.triangle.fill")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.orange)
                } else if workspaceMode == .photo {
                    Text("• 拖曳預覽圖可調整構圖")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    private var photoEmptyStage: some View {
        VStack(spacing: 14) {
            Image(systemName: "photo.on.rectangle.angled")
                .font(.system(size: 46))
                .foregroundStyle(Color.accentColor)

            Text("拖曳圖片到視窗，或點擊右側選擇照片")
                .font(.headline)

            Text("支援 PNG / JPG / HEIC / WebP，亦可使用 ⇧⌘V 貼上剪貼簿截圖。\n所有裁切、2D FFT 去摩爾紋與灰階運算皆於 Mac 本機完成。")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)

            HStack(spacing: 8) {
                PhotosPicker(selection: $selectedPhotoItem, matching: .images, photoLibrary: .shared()) {
                    Label("相簿 (⇧⌘O)", systemImage: "photo.on.rectangle")
                }
                .buttonStyle(.borderedProminent)

                Button("檔案 (⌘O)") {
                    openPhotoFilePanel()
                }
                .buttonStyle(.bordered)

                Button("貼上 (⇧⌘V)") {
                    pasteImageFromClipboard()
                }
                .buttonStyle(.bordered)
            }
            .padding(.top, 4)

            if isLoadingPhoto {
                ProgressView("正在載入相簿照片…")
                    .controlSize(.small)
                    .padding(.top, 2)
            }
        }
        .padding(28)
        .frame(maxWidth: 420)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? Color.accentColor : Color(nsColor: .separatorColor).opacity(0.5),
                    style: StrokeStyle(lineWidth: isDropTargeted ? 2 : 1, dash: [6, 5])
                )
        )
    }

    private func fittedCardSize(in container: CGSize, aspectRatio: CGFloat) -> CGSize {
        let maxW = max(60, container.width)
        let maxH = max(60, container.height)
        if maxW / maxH > aspectRatio {
            let h = maxH
            return CGSize(width: h * aspectRatio, height: h)
        } else {
            let w = maxW
            return CGSize(width: w, height: w / aspectRatio)
        }
    }

    // MARK: - Right Controls Column

    private var rightControlsColumn: some View {
        VStack(spacing: 12) {
            // Mode switcher + prominent top-right version badge
            HStack(spacing: 10) {
                Picker("模式", selection: $workspaceMode) {
                    ForEach(MacWorkspaceMode.allCases) { mode in
                        Label(mode.label, systemImage: mode.systemImage).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Text("v\(Self.appVersion)")
                    .font(.caption.weight(.bold).monospacedDigit())
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color.accentColor.opacity(0.14), in: Capsule())
                    .foregroundStyle(Color.accentColor)
            }

            if workspaceMode == .memo {
                memoEditorSection
            } else {
                photoControlsSection
            }

            // Shared 5-step grayscale tone selector
            HStack(spacing: 8) {
                Text("深淺")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .fixedSize()

                Picker("灰階深淺", selection: $toneLevel) {
                    ForEach(ToneLevel.allCases) { level in
                        Text(level.shortLabel).tag(level)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(transport.isPrinting)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))

            if let banner = activeStatusBanner {
                banner
            }

            // Print CTA + Ergonomic bottom-right Drop Zone
            HStack(spacing: 10) {
                bottomPrintButton
                bottomRightDropBox
            }
        }
        .padding(16)
    }

    private var memoEditorSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            Picker("便條樣式", selection: $memo.style) {
                ForEach(MemoNoteStyle.allCases) { style in
                    Text(style.displayName).tag(style)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()

            HStack(spacing: 8) {
                TextField("標題（選填，例如：今日待辦）", text: $memo.title)
                    .textFieldStyle(.roundedBorder)

                Toggle("時間", isOn: $memo.showTimestamp)
                    .toggleStyle(.checkbox)
            }

            VStack(spacing: 6) {
                TextEditor(text: $memo.body)
                    .font(.system(size: 14))
                    .scrollContentBackground(.hidden)
                    .padding(8)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.8)
                    )

                HStack(spacing: 8) {
                    Button("待辦範例") {
                        memo.style = .checklist
                        memo.title = "今日待辦"
                        memo.body = "- 回診與資料整理\n- 補買熱感相片紙\n- 寄出測試報告"
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Button("貼上文字") {
                        if let str = NSPasteboard.general.string(forType: .string), !str.isEmpty {
                            memo.body = str
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)

                    Spacer()

                    Button("清空") {
                        memo.title = ""
                        memo.body = ""
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                Text("字級")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                Picker("字級", selection: $memo.fontSize) {
                    ForEach(MemoFontSize.allCases) { size in
                        Text(size.displayName).tag(size)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()

                Picker("對齊", selection: $memo.alignment) {
                    ForEach(MemoTextAlignment.allCases) { align in
                        Text(align.displayName).tag(align)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 100)
            }

            quickOptionButtonsRow(includeDeMoire: false)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private var photoControlsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 6) {
                PhotosPicker(selection: $selectedPhotoItem, matching: .images, photoLibrary: .shared()) {
                    Label("相簿", systemImage: "photo.on.rectangle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)

                Button {
                    openPhotoFilePanel()
                } label: {
                    Label("檔案", systemImage: "folder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)

                Button {
                    pasteImageFromClipboard()
                } label: {
                    Label("貼上", systemImage: "doc.on.clipboard")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            .disabled(isLoadingPhoto)

            if isLoadingPhoto {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在載入相簿照片…")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            if sourceCGImage != nil {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("縮放比例")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(String(format: "%.2f×", crop.scale))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                        if crop.scale != 1.0 || crop.offsetX != 0 || crop.offsetY != 0 {
                            Button("重設裁切") {
                                crop.scale = 1.0
                                crop.offsetX = 0.0
                                crop.offsetY = 0.0
                                scheduleRender(immediate: true)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }

                    Slider(value: $crop.scale, in: 0.5...4.0, step: 0.05) { editing in
                        if !editing {
                            scheduleRender(immediate: true)
                        }
                    }
                    .onChange(of: crop.scale) { _ in
                        scheduleRender(immediate: false)
                    }
                }
                .padding(10)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))

                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Label("右上角姓名／註解", systemImage: "character.textbox")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if let style = processedOutput?.captionStyle {
                            Text(style.displayLabelZh)
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                        }
                        if !photoCaption.isEmpty {
                            Button("清空") {
                                photoCaption = ""
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                            .disabled(transport.isPrinting)
                        }
                    }

                    TextField("輸入姓名或備註（自動高對比）", text: $photoCaption)
                        .textFieldStyle(.roundedBorder)
                        .disabled(transport.isPrinting)
                }
                .padding(10)
                .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            } else {
                Text("尚未載入照片，請點擊上方按鈕或直接將圖片拖曳進視窗。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .center)
            }

            Spacer(minLength: 0)

            quickOptionButtonsRow(includeDeMoire: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func quickOptionButtonsRow(includeDeMoire: Bool) -> some View {
        HStack(spacing: 6) {
            if includeDeMoire {
                macToolbarToggle(
                    title: "旋轉 90°",
                    systemImage: "rotate.right",
                    isActive: false
                ) {
                    crop.quarterTurns = (crop.quarterTurns + 1) % 4
                    scheduleRender(immediate: true)
                }

                macToolbarToggle(
                    title: "去摩爾紋",
                    systemImage: "sparkles",
                    isActive: settings.paperConfig.antiMoireEnabled
                ) {
                    settings.paperConfig.antiMoireEnabled.toggle()
                }
            }

            let isGray16 = settings.paperConfig.renderMode == .grayscale16
            macToolbarToggle(
                title: isGray16 ? "16灰階" : "抖色",
                systemImage: isGray16 ? "circle.lefthalf.filled" : "checkerboard.rectangle",
                isActive: isGray16
            ) {
                settings.paperConfig.renderMode = isGray16 ? .ditheredMono : .grayscale16
            }

            macToolbarToggle(
                title: "反白",
                systemImage: "circle.righthalf.filled",
                isActive: invertColors
            ) {
                invertColors.toggle()
            }
        }
        .disabled(transport.isPrinting)
    }

    private func macToolbarToggle(
        title: String,
        systemImage: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: systemImage)
                    .font(.caption.weight(.semibold))
                Text(title)
                    .font(.caption.weight(.medium))
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 7)
            .foregroundStyle(isActive ? Color.white : Color.primary)
            .background(
                isActive ? Color.accentColor : Color(nsColor: .windowBackgroundColor),
                in: RoundedRectangle(cornerRadius: 8, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(
                        isActive ? Color.clear : Color(nsColor: .separatorColor).opacity(0.6),
                        lineWidth: 0.7
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private var activeStatusBanner: AnyView? {
        if let outcome = printOutcome {
            switch outcome {
            case .confirmedPrinted:
                return AnyView(statusBannerRow(icon: "checkmark.circle.fill", text: "已列印完成", tint: .green))
            case .ambiguousResult(let detail):
                return AnyView(statusBannerRow(icon: "exclamationmark.triangle.fill", text: detail, tint: .orange))
            case .failed(let message):
                return AnyView(statusBannerRow(icon: "xmark.octagon.fill", text: message, tint: .red))
            }
        }
        if let errorMessage {
            return AnyView(statusBannerRow(icon: "exclamationmark.circle.fill", text: errorMessage, tint: .red))
        }
        if case .failed(let message) = transport.connectionState {
            return AnyView(statusBannerRow(icon: "bolt.slash.fill", text: message, tint: .red))
        }
        if let hb = transport.lastHeartbeat {
            if !hb.lidClosed {
                return AnyView(statusBannerRow(icon: "exclamationmark.triangle.fill", text: "印表機上蓋未關緊，請蓋好後再試。", tint: .orange))
            }
            if !hb.paperInserted {
                return AnyView(statusBannerRow(icon: "doc.badge.ellipsis", text: "印表機偵測不到紙張，請確認已裝紙。", tint: .red))
            }
        }
        return nil
    }

    private func statusBannerRow(icon: String, text: String, tint: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: icon)
            Text(text)
                .font(.caption.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
    }

    private var bottomPrintButton: some View {
        let isCoolingDown = cooldownRemainingSeconds > 0
        let isDisabled = transport.isPrinting
            || isCoolingDown
            || processedOutput == nil
            || (workspaceMode == .photo && sourceCGImage == nil)

        return Button {
            handlePrintButtonTap()
        } label: {
            HStack(spacing: 8) {
                if transport.isPrinting {
                    ProgressView()
                        .controlSize(.small)
                    let pct = Int((printProgress * 100).rounded())
                    Text(printStatusText.isEmpty ? "列印中 \(pct)%…" : "\(printStatusText) \(pct)%")
                        .font(.headline.monospacedDigit())
                } else if isCoolingDown {
                    Image(systemName: "clock")
                    Text("已送出列印 (\(cooldownRemainingSeconds)s)")
                        .font(.headline.monospacedDigit())
                } else {
                    Image(systemName: "printer.fill")
                    Text("列印 1 張")
                        .font(.headline)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 10)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(isDisabled)
    }

    private var bottomRightDropBox: some View {
        VStack(spacing: 3) {
            Image(systemName: "arrow.down.doc")
                .font(.subheadline.weight(.semibold))
            Text("拖放圖片至此")
                .font(.caption2.weight(.medium))
        }
        .foregroundStyle(isDropTargeted ? Color.accentColor : .secondary)
        .frame(width: 96, height: 48)
        .background(
            isDropTargeted ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor),
            in: RoundedRectangle(cornerRadius: 10, style: .continuous)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    isDropTargeted ? Color.accentColor : Color(nsColor: .separatorColor).opacity(0.7),
                    style: StrokeStyle(lineWidth: 1.2, dash: [4, 3])
                )
        )
        .onTapGesture {
            openPhotoFilePanel()
        }
        .help("點擊或從桌面拖放照片到此處切換為照片列印模式")
    }

    // MARK: - Rendering Pipeline

    private func scheduleRender(immediate: Bool) {
        renderTask?.cancel()

        let mode = workspaceMode
        let paperConfig = settings.paperConfig
        let currentCrop = mode == .photo ? crop : CropTransform()
        let currentMemo = memo
        let photoImage = sourceCGImage
        let antiMoire = mode == .photo ? paperConfig.antiMoireEnabled : false

        if mode == .photo && photoImage == nil {
            processedOutput = nil
            isRendering = false
            return
        }

        let memoHash = hashMemo(currentMemo)
        let imageIdentity = photoImage.map { ObjectIdentifier($0) }
        let stageKey = StageCacheKey(
            mode: mode,
            imageIdentity: imageIdentity,
            memoHash: memoHash,
            widthPx: paperConfig.widthPx,
            heightPx: paperConfig.heightPx,
            crop: currentCrop,
            antiMoireEnabled: antiMoire
        )

        let currentCaption = mode == .photo ? photoCaption : ""
        let adjustments = ImageAdjustmentOptions(
            toneOffset: toneLevel.toneOffset,
            antiMoireEnabled: antiMoire,
            invertColors: invertColors,
            captionText: currentCaption
        )

        if cachedStageKey == stageKey, let existingStage = cachedStage {
            renderTask = Task {
                let output: ProcessedPrintOutput? = await withCheckedContinuation { continuation in
                    DispatchQueue.global(qos: .userInitiated).async {
                        let rendered = PhotoPrintProcessor.applyToneAndFinalize(
                            stage: existingStage,
                            paperConfig: paperConfig,
                            adjustments: adjustments
                        )
                        continuation.resume(returning: rendered)
                    }
                }
                guard !Task.isCancelled else { return }
                self.processedOutput = output
                self.isRendering = false
            }
            return
        }

        isRendering = mode == .photo
        renderTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 55_000_000)
                if Task.isCancelled { return }
            }

            let outputPayload: (PreparedLuminanceStage?, ProcessedPrintOutput?, Bool) = await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    var renderedMemoTruncated = false
                    let baseImage: CGImage?
                    if mode == .memo {
                        let memoRes = MemoNoteRenderer.render(content: currentMemo, paperConfig: paperConfig)
                        renderedMemoTruncated = memoRes?.didTruncate ?? false
                        baseImage = memoRes?.cgImage
                    } else {
                        baseImage = photoImage
                    }

                    guard let cgImg = baseImage,
                          let newStage = PhotoPrintProcessor.prepareLuminanceStage(
                            cgImage: cgImg,
                            paperConfig: paperConfig,
                            crop: currentCrop,
                            antiMoireEnabled: antiMoire
                          ) else {
                        continuation.resume(returning: (nil, nil, renderedMemoTruncated))
                        return
                    }

                    let rendered = PhotoPrintProcessor.applyToneAndFinalize(
                        stage: newStage,
                        paperConfig: paperConfig,
                        adjustments: adjustments
                    )
                    continuation.resume(returning: (newStage, rendered, renderedMemoTruncated))
                }
            }

            guard !Task.isCancelled else { return }
            if let newStage = outputPayload.0 {
                self.cachedStage = newStage
                self.cachedStageKey = stageKey
            }
            self.memoDidTruncate = outputPayload.2
            self.processedOutput = outputPayload.1
            self.isRendering = false
        }
    }

    private func hashMemo(_ content: MemoNoteContent) -> Int {
        var hasher = Hasher()
        hasher.combine(content.title)
        hasher.combine(content.body)
        hasher.combine(content.showTimestamp)
        hasher.combine(content.style)
        hasher.combine(content.fontSize)
        hasher.combine(content.alignment)
        return hasher.finalize()
    }

    // MARK: - Print & Cooldown

    private func handlePrintButtonTap() {
        guard !transport.isPrinting, cooldownRemainingSeconds == 0 else { return }

        if !transport.connectionState.isConnected && settings.savedPrinterUUID == nil {
            showPrinterPicker = true
            return
        }

        guard let job = processedOutput?.job else { return }
        let config = settings.paperConfig

        printOutcome = nil
        printProgress = 0.0
        printStatusText = "準備送印…"

        Task {
            let outcome = await transport.printLabel(job: job, paperConfig: config) { message, progress in
                self.printStatusText = message
                self.printProgress = progress
            }
            self.printOutcome = outcome
            if case .confirmedPrinted = outcome {
                self.showPrintSentAlert = true
                self.startPrintCooldown(seconds: 15)
            }
        }
    }

    private func startPrintCooldown(seconds: Int) {
        cooldownTask?.cancel()
        cooldownRemainingSeconds = seconds
        cooldownTask = Task {
            for remaining in stride(from: seconds - 1, through: 0, by: -1) {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                if Task.isCancelled { return }
                await MainActor.run {
                    self.cooldownRemainingSeconds = remaining
                }
            }
        }
    }

    // MARK: - File / Drag-Drop / Clipboard Loading

    private func openPhotoFilePanel() {
        let panel = NSOpenPanel()
        panel.title = "選擇要列印的照片"
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.canChooseFiles = true

        if panel.runModal() == .OK, let url = panel.url {
            if let cgImage = loadNormalizedCGImage(fromURL: url) {
                applyPickedPhoto(cgImage)
            } else {
                errorMessage = "無法讀取所選圖片檔案。"
            }
        }
    }

    private func pasteImageFromClipboard() {
        let pb = NSPasteboard.general
        if let data = pb.data(forType: .png) ?? pb.data(forType: .tiff),
           let cgImage = loadNormalizedCGImage(fromData: data) {
            applyPickedPhoto(cgImage)
            return
        }
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           let first = urls.first,
           let cgImage = loadNormalizedCGImage(fromURL: first) {
            applyPickedPhoto(cgImage)
            return
        }
        errorMessage = "剪貼簿中沒有可用的圖片。"
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    let resolvedURL: URL?
                    if let data = item as? Data {
                        resolvedURL = URL(dataRepresentation: data, relativeTo: nil)
                    } else if let url = item as? URL {
                        resolvedURL = url
                    } else {
                        resolvedURL = nil
                    }
                    guard let url = resolvedURL, let cgImg = loadNormalizedCGImage(fromURL: url) else {
                        return
                    }
                    DispatchQueue.main.async {
                        applyPickedPhoto(cgImg)
                    }
                }
                return true
            }
            if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    guard let data, let cgImg = loadNormalizedCGImage(fromData: data) else {
                        return
                    }
                    DispatchQueue.main.async {
                        applyPickedPhoto(cgImg)
                    }
                }
                return true
            }
        }
        return false
    }

    private func applyPickedPhoto(_ cgImage: CGImage) {
        errorMessage = nil
        printOutcome = nil
        sourceCGImage = cgImage
        workspaceMode = .photo
        crop = defaultCrop(for: cgImage, paperConfig: settings.paperConfig)
        toneLevel = .standard
        invertColors = false
        photoCaption = ""
        cachedStage = nil
        cachedStageKey = nil
        scheduleRender(immediate: true)
    }

    private func defaultCrop(for cgImage: CGImage, paperConfig: LabelPaperConfig) -> CropTransform {
        let imageIsLandscape = cgImage.width > cgImage.height
        let imageIsPortrait = cgImage.height > cgImage.width
        let paperIsPortrait = paperConfig.heightPx > paperConfig.widthPx
        let paperIsLandscape = paperConfig.widthPx > paperConfig.heightPx
        let quarterTurns = ((imageIsLandscape && paperIsPortrait) || (imageIsPortrait && paperIsLandscape)) ? 1 : 0
        return CropTransform(scale: 1.0, offsetX: 0.0, offsetY: 0.0, quarterTurns: quarterTurns)
    }

    private func loadNormalizedCGImage(fromURL url: URL) -> CGImage? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil) else {
            return nil
        }
        return makeTransformedCGImage(from: src)
    }

    private func loadNormalizedCGImage(fromData data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else {
            return nil
        }
        return makeTransformedCGImage(from: src)
    }

    private func loadPhotoFromLibrary(_ item: PhotosPickerItem) {
        isLoadingPhoto = true
        errorMessage = nil

        Task {
            do {
                guard let data = try await item.loadTransferable(type: Data.self),
                      let cgImage = loadNormalizedCGImage(fromData: data) else {
                    await MainActor.run {
                        self.isLoadingPhoto = false
                        self.selectedPhotoItem = nil
                        self.errorMessage = "無法從相簿讀取此照片。"
                    }
                    return
                }
                await MainActor.run {
                    self.isLoadingPhoto = false
                    self.selectedPhotoItem = nil
                    self.applyPickedPhoto(cgImage)
                }
            } catch {
                await MainActor.run {
                    self.isLoadingPhoto = false
                    self.selectedPhotoItem = nil
                    self.errorMessage = "無法從相簿讀取此照片。"
                }
            }
        }
    }

    private func makeTransformedCGImage(from source: CGImageSource) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 4096,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
            ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

private extension View {
    @ViewBuilder
    func applyMacPhotosPickerSheet(
        isPresented: Binding<Bool>,
        selection: Binding<PhotosPickerItem?>
    ) -> some View {
        if #available(macOS 14.0, *) {
            self.photosPicker(isPresented: isPresented, selection: selection, matching: .images, photoLibrary: .shared())
        } else {
            self
        }
    }
}
