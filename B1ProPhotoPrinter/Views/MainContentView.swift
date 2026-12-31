import SwiftUI
import UIKit

private enum WorkspaceMode: String, CaseIterable, Identifiable {
    case photo
    case memo

    var id: String { rawValue }

    var label: String {
        switch self {
        case .photo: return "照片"
        case .memo: return "便條紙"
        }
    }
}

struct MainContentView: View {
    @ObservedObject var settings: AppSettingsStore
    @ObservedObject var transport: B1ProBluetoothTransport

    @State private var hasPresentedInitialPicker = false
    @State private var showPhotoPicker = false
    @State private var showPrinterPicker = false
    @State private var showPaperSettings = false

    @State private var isLoadingPhoto = false
    @State private var pickerErrorMessage: String?

    @State private var workspaceMode: WorkspaceMode = .photo
    @State private var memo = MemoNoteContent(
        title: "今日便條",
        body: "- 確認事項與文件\n- 補印備忘貼紙\n- 下班前整理桌面",
        showTimestamp: true,
        style: .checklist,
        fontSize: .medium,
        alignment: .leading
    )
    @State private var memoDidTruncate: Bool = false
    @State private var showMemoEditor: Bool = false

    @State private var sourceCGImage: CGImage?
    @State private var crop = CropTransform()
    @State private var toneLevel: ToneLevel = .standard
    @State private var invertColors: Bool = false
    @State private var photoCaption: String = ""
    @FocusState private var isCaptionFieldFocused: Bool

    @State private var cachedStage: PreparedLuminanceStage?
    @State private var cachedStageKey: StageCacheKey?
    @State private var processedOutput: ProcessedPrintOutput?
    @State private var isRendering = false
    @State private var renderTask: Task<Void, Never>?

    private struct StageCacheKey: Equatable {
        let mode: WorkspaceMode
        let imageIdentity: ObjectIdentifier?
        let memoHash: Int
        let widthPx: Int
        let heightPx: Int
        let crop: CropTransform
        let antiMoireEnabled: Bool
    }

    // Smooth interactive gesture deltas committed when gesture ends
    @State private var liveDragOffset: CGSize = .zero
    @State private var livePinchScale: CGFloat = 1.0

    @State private var printProgress: Double = 0.0
    @State private var printStatusText: String = ""
    @State private var printOutcome: PrintOutcome?

    var body: some View {
        NavigationStack {
            VStack(spacing: 10) {
                topStatusBar
                    .padding(.horizontal, 16)
                    .padding(.top, 8)

                HStack(spacing: 8) {
                    Picker("模式", selection: $workspaceMode) {
                        ForEach(WorkspaceMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .disabled(transport.isPrinting)

                    Text(appVersionBadgeText)
                        .font(.caption.weight(.bold).monospacedDigit())
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(Color.accentColor.opacity(0.14), in: Capsule())
                        .foregroundStyle(Color.accentColor)
                        .fixedSize()
                }
                .padding(.horizontal, 16)

                if workspaceMode == .memo || sourceCGImage != nil {
                    previewStage
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, 16)

                    controlsPanel
                        .padding(.horizontal, 16)

                    if let banner = activeStatusBanner {
                        banner
                            .padding(.horizontal, 16)
                    }

                    bottomPrintButton
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                } else {
                    emptyStateView
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .padding(.horizontal, 24)
                }
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationBarHidden(true)
            .onAppear {
                if !hasPresentedInitialPicker && sourceCGImage == nil && workspaceMode == .photo {
                    hasPresentedInitialPicker = true
                    showPhotoPicker = true
                } else {
                    scheduleRender(immediate: true)
                }
            }
            .onChange(of: workspaceMode) { _ in
                printOutcome = nil
                if workspaceMode == .memo || sourceCGImage != nil {
                    scheduleRender(immediate: true)
                }
            }
            .onChange(of: memo) { _ in
                if workspaceMode == .memo {
                    scheduleRender(immediate: true)
                }
            }
            .onChange(of: settings.paperConfig) { _ in
                if workspaceMode == .memo || sourceCGImage != nil {
                    scheduleRender(immediate: true)
                }
            }
            .onChange(of: toneLevel) { _ in
                if workspaceMode == .memo || sourceCGImage != nil {
                    scheduleRender(immediate: true)
                }
            }
            .onChange(of: invertColors) { _ in
                if workspaceMode == .memo || sourceCGImage != nil {
                    scheduleRender(immediate: true)
                }
            }
            .onChange(of: photoCaption) { _ in
                if workspaceMode == .photo && sourceCGImage != nil {
                    scheduleRender(immediate: true)
                }
            }
            .sheet(isPresented: $showPhotoPicker) {
                PhotoPickerView(
                    onBeginLoading: {
                        showPhotoPicker = false
                        isLoadingPhoto = true
                        pickerErrorMessage = nil
                        printOutcome = nil
                    },
                    onImagePicked: { cgImage in
                        isLoadingPhoto = false
                        pickerErrorMessage = nil
                        sourceCGImage = cgImage
                        crop = defaultCrop(for: cgImage, paperConfig: settings.paperConfig)
                        toneLevel = .standard
                        invertColors = false
                        photoCaption = ""
                        isCaptionFieldFocused = false
                        cachedStage = nil
                        cachedStageKey = nil
                        liveDragOffset = .zero
                        livePinchScale = 1.0
                        printOutcome = nil
                        scheduleRender(immediate: true)
                    },
                    onCancelled: {
                        showPhotoPicker = false
                        isLoadingPhoto = false
                    },
                    onError: { message in
                        showPhotoPicker = false
                        isLoadingPhoto = false
                        pickerErrorMessage = message
                    }
                )
                .ignoresSafeArea()
            }
            .sheet(isPresented: $showPrinterPicker) {
                PrinterPickerSheet(settings: settings, transport: transport)
            }
            .sheet(isPresented: $showPaperSettings) {
                PaperSettingsSheet(settings: settings)
            }
            .sheet(isPresented: $showMemoEditor) {
                MemoEditorSheet(memo: $memo)
            }
        }
    }

    // MARK: - Top Bar

    private var appVersionBadgeText: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.3.0"
        return "v\(short)"
    }

    private var topStatusBar: some View {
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
                .padding(.vertical, 8)
                .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                .overlay(
                    Capsule()
                        .strokeBorder(Color(.separator).opacity(0.4), lineWidth: 0.5)
                )
            }
            .buttonStyle(.plain)
            .disabled(transport.isPrinting)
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
                        .lineLimit(1)

                    if !hb.lidClosed {
                        statusWarningChip("上蓋未關", color: .orange)
                    } else if !hb.paperInserted {
                        statusWarningChip("缺紙", color: .red)
                    }
                } else {
                    Text("\(connected.shortModelName) · 已連線")
                        .font(.caption.weight(.semibold))
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemGroupedBackground), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.green.opacity(0.45), lineWidth: 0.8)
            )

        case .connecting:
            HStack(spacing: 6) {
                ProgressView()
                    .scaleEffect(0.75)
                Text("連線中…")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemGroupedBackground), in: Capsule())

        case .failed:
            HStack(spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                Text("連線印表機")
                    .font(.caption.weight(.semibold))
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemGroupedBackground), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.orange.opacity(0.5), lineWidth: 0.8)
            )

        case .disconnected:
            HStack(spacing: 6) {
                Image(systemName: "printer")
                    .font(.caption.weight(.semibold))
                Text("連線印表機")
                    .font(.caption.weight(.semibold))
            }
            .foregroundStyle(.tint)
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemGroupedBackground), in: Capsule())
            .overlay(
                Capsule()
                    .strokeBorder(Color.accentColor.opacity(0.35), lineWidth: 0.8)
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

    // MARK: - Center WYSIWYG Preview Stage

    private var previewStage: some View {
        let previewWidth = processedOutput?.widthPx ?? settings.paperConfig.widthPx
        let previewHeight = processedOutput?.heightPx ?? settings.paperConfig.heightPx
        let aspectRatio = CGFloat(previewWidth) / CGFloat(max(1, previewHeight))

        return VStack(spacing: 8) {
            GeometryReader { proxy in
                let cardSize = fittedCardSize(in: proxy.size, aspectRatio: aspectRatio)

                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(Color.white)
                        .shadow(color: .black.opacity(0.12), radius: 10, x: 0, y: 4)

                    if let output = processedOutput {
                        Image(decorative: output.previewCGImage, scale: 1.0, orientation: .up)
                            .resizable()
                            .interpolation(.none)
                            .scaledToFill()
                            .frame(width: cardSize.width, height: cardSize.height)
                            .scaleEffect(workspaceMode == .photo ? livePinchScale : 1.0)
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
                                    .scaleEffect(0.75)
                                    .padding(6)
                                    .background(.ultraThinMaterial, in: Circle())
                            }
                            Spacer()
                        }
                        .padding(8)
                    }
                }
                .frame(width: cardSize.width, height: cardSize.height)
                .contentShape(Rectangle())
                .onTapGesture {
                    if isCaptionFieldFocused {
                        isCaptionFieldFocused = false
                    }
                    if workspaceMode == .memo && !transport.isPrinting {
                        showMemoEditor = true
                    }
                }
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
                .simultaneousGesture(
                    MagnificationGesture()
                        .onChanged { value in
                            guard workspaceMode == .photo, !transport.isPrinting else { return }
                            livePinchScale = value
                        }
                        .onEnded { value in
                            guard workspaceMode == .photo, !transport.isPrinting else {
                                livePinchScale = 1.0
                                return
                            }
                            crop.scale = min(max(crop.scale * Double(value), 0.5), 6.0)
                            livePinchScale = 1.0
                            scheduleRender(immediate: true)
                        }
                )
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }

            HStack(spacing: 8) {
                Text("\(previewWidth) × \(previewHeight) px · 300 dpi")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                Text("•")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                if workspaceMode == .memo {
                    if memoDidTruncate {
                        Text("文字超出紙張高度")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.orange)
                    } else {
                        Text("點擊預覽編輯便條")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Text("拖曳移動 · 雙指縮放")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if crop.scale != 1.0 || crop.offsetX != 0 || crop.offsetY != 0 {
                        Button {
                            crop.scale = 1.0
                            crop.offsetX = 0.0
                            crop.offsetY = 0.0
                            liveDragOffset = .zero
                            livePinchScale = 1.0
                            scheduleRender(immediate: true)
                        } label: {
                            Text("重設裁切")
                                .font(.caption2.weight(.semibold))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.accentColor.opacity(0.14), in: Capsule())
                                .foregroundStyle(.tint)
                        }
                        .buttonStyle(.plain)
                        .disabled(transport.isPrinting)
                    }
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func fittedCardSize(in container: CGSize, aspectRatio: CGFloat) -> CGSize {
        let maxW = max(40, container.width)
        let maxH = max(40, container.height)
        if maxW / maxH > aspectRatio {
            let h = maxH
            return CGSize(width: h * aspectRatio, height: h)
        } else {
            let w = maxW
            return CGSize(width: w, height: w / aspectRatio)
        }
    }

    // MARK: - Tone Slider & Quick Toolbar

    private var controlsPanel: some View {
        VStack(spacing: 10) {
            if workspaceMode == .memo {
                Picker("便條樣式", selection: $memo.style) {
                    ForEach(MemoNoteStyle.allCases) { style in
                        Text(style.displayName).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .disabled(transport.isPrinting)
            } else {
                HStack(spacing: 8) {
                    Image(systemName: "character.textbox")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    TextField("右上角姓名／註解（選填）", text: $photoCaption)
                        .font(.subheadline)
                        .submitLabel(.done)
                        .focused($isCaptionFieldFocused)
                        .onSubmit {
                            isCaptionFieldFocused = false
                        }
                        .disabled(transport.isPrinting)

                    if let style = processedOutput?.captionStyle {
                        Text(style.displayLabelZh)
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.14), in: Capsule())
                            .foregroundStyle(Color.accentColor)
                            .fixedSize()
                    }

                    if !photoCaption.isEmpty {
                        Button {
                            photoCaption = ""
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.subheadline)
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(.plain)
                        .disabled(transport.isPrinting)
                        .accessibilityLabel("清空註解")
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }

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
                .disabled(transport.isPrinting)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12, style: .continuous))

            if workspaceMode == .memo {
                HStack(spacing: 6) {
                    compactToolbarButton(
                        title: "編輯文字",
                        systemImage: "square.and.pencil",
                        isActive: false
                    ) {
                        showMemoEditor = true
                    }

                    compactToolbarButton(
                        title: "字:\(memo.fontSize.displayName)",
                        systemImage: "textformat.size",
                        isActive: false
                    ) {
                        cycleMemoFontSize()
                    }

                    compactToolbarButton(
                        title: "貼上",
                        systemImage: "doc.on.clipboard",
                        isActive: false
                    ) {
                        if let str = UIPasteboard.general.string, !str.isEmpty {
                            memo.body = str
                        }
                    }

                    let isGray16 = settings.paperConfig.renderMode == .grayscale16
                    compactToolbarButton(
                        title: isGray16 ? "16灰階" : "抖色",
                        systemImage: isGray16 ? "circle.lefthalf.filled" : "checkerboard.rectangle",
                        isActive: isGray16
                    ) {
                        settings.paperConfig.renderMode = isGray16 ? .ditheredMono : .grayscale16
                    }

                    compactToolbarButton(
                        title: "反白",
                        systemImage: "circle.righthalf.filled",
                        isActive: invertColors
                    ) {
                        invertColors.toggle()
                    }
                }
                .disabled(transport.isPrinting)
            } else {
                HStack(spacing: 6) {
                    compactToolbarButton(
                        title: "旋轉 90°",
                        systemImage: "rotate.right",
                        isActive: false
                    ) {
                        crop.quarterTurns = (crop.quarterTurns + 1) % 4
                        scheduleRender(immediate: true)
                    }

                    compactToolbarButton(
                        title: "去摩爾紋",
                        systemImage: "sparkles",
                        isActive: settings.paperConfig.antiMoireEnabled
                    ) {
                        settings.paperConfig.antiMoireEnabled.toggle()
                    }

                    let isGray16 = settings.paperConfig.renderMode == .grayscale16
                    compactToolbarButton(
                        title: isGray16 ? "16灰階" : "抖色",
                        systemImage: isGray16 ? "circle.lefthalf.filled" : "checkerboard.rectangle",
                        isActive: isGray16
                    ) {
                        settings.paperConfig.renderMode = isGray16 ? .ditheredMono : .grayscale16
                    }

                    compactToolbarButton(
                        title: "反白",
                        systemImage: "circle.righthalf.filled",
                        isActive: invertColors
                    ) {
                        invertColors.toggle()
                    }

                    compactToolbarButton(
                        title: "換照片",
                        systemImage: "photo.on.rectangle",
                        isActive: false
                    ) {
                        showPhotoPicker = true
                    }
                }
                .disabled(transport.isPrinting)
            }
        }
    }

    private func cycleMemoFontSize() {
        let all = MemoFontSize.allCases
        if let idx = all.firstIndex(of: memo.fontSize) {
            memo.fontSize = all[(idx + 1) % all.count]
        }
    }

    private func compactToolbarButton(
        title: String,
        systemImage: String,
        isActive: Bool,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            VStack(spacing: 4) {
                Image(systemName: systemImage)
                    .font(.subheadline.weight(.semibold))
                Text(title)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .padding(.horizontal, 2)
            .foregroundStyle(isActive ? Color.white : Color.primary)
            .background(
                isActive ? Color.accentColor : Color(.secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 10, style: .continuous)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isActive ? Color.clear : Color(.separator).opacity(0.4),
                        lineWidth: 0.5
                    )
            )
        }
        .buttonStyle(.plain)
    }

    private func defaultCrop(for cgImage: CGImage, paperConfig: LabelPaperConfig) -> CropTransform {
        let imageIsLandscape = cgImage.width > cgImage.height
        let imageIsPortrait = cgImage.height > cgImage.width
        let paperIsPortrait = paperConfig.heightPx > paperConfig.widthPx
        let paperIsLandscape = paperConfig.widthPx > paperConfig.heightPx
        let quarterTurns = ((imageIsLandscape && paperIsPortrait) || (imageIsPortrait && paperIsLandscape)) ? 1 : 0
        return CropTransform(scale: 1.0, offsetX: 0.0, offsetY: 0.0, quarterTurns: quarterTurns)
    }

    // MARK: - Status Banner

    private var activeStatusBanner: AnyView? {
        if let outcome = printOutcome {
            switch outcome {
            case .confirmedPrinted:
                return AnyView(
                    statusBannerRow(
                        icon: "checkmark.circle.fill",
                        text: "已列印完成",
                        tint: .green
                    )
                )
            case .ambiguousResult(let detail):
                return AnyView(
                    statusBannerRow(
                        icon: "exclamationmark.triangle.fill",
                        text: detail,
                        tint: .orange
                    )
                )
            case .failed(let message):
                return AnyView(
                    statusBannerRow(
                        icon: "xmark.octagon.fill",
                        text: message,
                        tint: .red
                    )
                )
            }
        }

        if let pickerErrorMessage {
            return AnyView(
                statusBannerRow(
                    icon: "exclamationmark.circle.fill",
                    text: pickerErrorMessage,
                    tint: .red
                )
            )
        }

        if case .failed(let message) = transport.connectionState {
            return AnyView(
                statusBannerRow(
                    icon: "bolt.slash.fill",
                    text: message,
                    tint: .red
                )
            )
        }

        if let hb = transport.lastHeartbeat {
            if !hb.lidClosed {
                return AnyView(
                    statusBannerRow(
                        icon: "exclamationmark.triangle.fill",
                        text: "印表機上蓋未關緊，請蓋好上蓋後再列印。",
                        tint: .orange
                    )
                )
            }
            if !hb.paperInserted {
                return AnyView(
                    statusBannerRow(
                        icon: "doc.badge.ellipsis",
                        text: "印表機偵測不到紙張，請確認已裝入貼紙或相片紙。",
                        tint: .red
                    )
                )
            }
        }

        return nil
    }

    private func statusBannerRow(icon: String, text: String, tint: Color) -> some View {
        HStack(alignment: .center, spacing: 8) {
            Image(systemName: icon)
                .font(.subheadline)
            Text(text)
                .font(.caption.weight(.medium))
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: - Bottom CTA

    private var bottomPrintButton: some View {
        Button {
            handlePrintButtonTap()
        } label: {
            HStack(spacing: 8) {
                if transport.isPrinting {
                    ProgressView()
                        .tint(.white)
                    let pct = Int((printProgress * 100).rounded())
                    let label = printStatusText.isEmpty
                        ? "列印中 \(pct)%…"
                        : (printStatusText.contains("%") ? printStatusText : "\(printStatusText) \(pct)%")
                    Text(label)
                        .font(.headline.monospacedDigit())
                } else {
                    Image(systemName: "printer.fill")
                    Text("列印 1 張")
                        .font(.headline)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .disabled(transport.isPrinting || processedOutput == nil || isLoadingPhoto)
    }

    // MARK: - Empty State

    private var emptyStateView: some View {
        VStack(spacing: 18) {
            if isLoadingPhoto {
                ProgressView()
                    .controlSize(.large)
                Text("正在於本機記憶體載入照片…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                Image(systemName: "photo.on.rectangle.angled")
                    .font(.system(size: 52))
                    .foregroundStyle(.tint)

                VStack(spacing: 6) {
                    Text("選擇要列印的照片")
                        .font(.title3.weight(.semibold))
                    Text("所有影像皆僅於 iPhone 本機記憶體轉換為 300 dpi 熱感應訊號，不上傳、不寫入磁碟。")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                if let pickerErrorMessage {
                    statusBannerRow(
                        icon: "exclamationmark.circle.fill",
                        text: pickerErrorMessage,
                        tint: .red
                    )
                }

                VStack(spacing: 10) {
                    Button {
                        showPhotoPicker = true
                    } label: {
                        Label("從相簿選擇照片", systemImage: "photo.fill")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)

                    Button {
                        workspaceMode = .memo
                    } label: {
                        Label("切換到便條紙模式", systemImage: "note.text")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                    Button {
                        showPrinterPicker = true
                    } label: {
                        Label("印表機與測試圖", systemImage: "printer.dotmatrix")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                }
                .padding(.top, 4)
            }
        }
        .padding(24)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - Rendering & Printing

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

            let result: (PreparedLuminanceStage?, ProcessedPrintOutput?, Bool) = await withCheckedContinuation { continuation in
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
            if let newStage = result.0 {
                self.cachedStage = newStage
                self.cachedStageKey = stageKey
            }
            self.memoDidTruncate = result.2
            self.processedOutput = result.1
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

    private func handlePrintButtonTap() {
        isCaptionFieldFocused = false
        guard !transport.isPrinting else { return }

        if !transport.connectionState.isConnected && settings.savedPrinterUUID == nil {
            showPrinterPicker = true
            return
        }

        guard let job = processedOutput?.job else { return }
        let paperConfig = settings.paperConfig

        printOutcome = nil
        printProgress = 0.0
        printStatusText = "準備送印…"

        Task {
            let outcome = await transport.printLabel(job: job, paperConfig: paperConfig) { message, progress in
                self.printStatusText = message
                self.printProgress = progress
            }
            self.printOutcome = outcome
        }
    }
}
