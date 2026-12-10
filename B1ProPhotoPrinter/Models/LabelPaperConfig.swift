import Foundation

/// Supported 300 dpi NIIMBOT Pro printer models sharing Protocol V4 + 16-grayscale (`0x8D`).
public enum SupportedProModel: UInt16, CaseIterable, Equatable, Sendable {
    case b1Pro = 4097  // 0x1001
    case b21Pro = 785  // 0x0311

    public var displayName: String {
        switch self {
        case .b1Pro: return "NIIMBOT B1 Pro"
        case .b21Pro: return "NIIMBOT B21 Pro"
        }
    }

    public var shortName: String {
        switch self {
        case .b1Pro: return "B1 Pro"
        case .b21Pro: return "B21 Pro"
        }
    }

    public static func from(modelId: UInt16) -> SupportedProModel? {
        SupportedProModel(rawValue: modelId)
    }
}

/// Hardware constants for supported NIIMBOT 300 dpi Pro models (B1 Pro & B21 Pro).
public enum B1ProSpecs {
    public static let modelId: UInt16 = 4097 // 0x1001 (B1 Pro)
    public static let b21ProModelId: UInt16 = 785 // 0x0311 (B21 Pro)
    public static let standardB1ModelId: UInt16 = 4096 // 0x1000
    public static let standardB21ModelIds: Set<UInt16> = [768, 771, 775] // B21 / B21_C2B (203 dpi)
    public static let dpi: Double = 300.0
    public static let pxPerMm: Double = 300.0 / 25.4 // 11.811023622...
    /// Hardware-verified B1 Pro / B21 Pro printhead width in pixels (columns 0...575).
    public static let maxPrintheadWidthPx: Int = 576
    public static let minWidthMm: Double = 20.0
    public static let maxWidthMm: Double = 50.0
    public static let minHeightMm: Double = 15.0
    public static let maxHeightMm: Double = 150.0

    public static let serviceUUIDString = "E7810A71-73ae-499d-8c15-faa9aef0c3f2".uppercased()
    public static let characteristicUUIDString = "BEF8D6C9-9C21-4C9E-B632-BD58C1009F9F"

    public static func matchesSupportedAdvertisedName(_ name: String) -> Bool {
        let upper = name.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        return upper.hasPrefix("B1") || upper.hasPrefix("B21")
    }
}

/// NIIMBOT label stock types (`SetLabelType` 0x23).
public enum NiimbotLabelType: UInt8, CaseIterable, Codable, Identifiable, Sendable {
    case withGaps = 1
    case blackMark = 2
    case continuous = 3
    case perforated = 4
    case transparent = 5
    case blackMarkGap = 10

    public var id: UInt8 { rawValue }

    public var displayName: String {
        switch self {
        case .withGaps:
            return "間隙紙（含相片貼紙）"
        case .blackMark:
            return "黑標／相片定位紙"
        case .continuous:
            return "連續紙"
        case .perforated:
            return "穿孔／摺線相片紙"
        case .transparent:
            return "透明紙"
        case .blackMarkGap:
            return "黑標間隙紙"
        }
    }
}

/// Output raster mode for NIIMBOT B1 Pro 300 dpi printing.
public enum PrintRenderMode: String, CaseIterable, Codable, Identifiable, Sendable {
    /// Hardware-verified v4 1-bit total-mode (`0x84`/`0x85`) with serpentine Floyd-Steinberg dithering.
    case ditheredMono
    /// Native 16-level grayscale (`0x8D` PrintBitmapRowGray) per niimbluelib D110MV4 spec.
    case grayscale16

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .ditheredMono:
            return "黑白抖色（300 dpi）"
        case .grayscale16:
            return "16 階灰階（300 dpi）"
        }
    }

    public var shortLabel: String {
        switch self {
        case .ditheredMono:
            return "抖色"
        case .grayscale16:
            return "16灰階"
        }
    }
}

/// Common NIIMBOT B1 Pro sticker / photo paper sizes.
public enum LabelPaperPreset: String, CaseIterable, Codable, Identifiable, Sendable {
    case t54x80Photo
    case t50x80
    case t50x70
    case t50x65
    case t50x50
    case t50x30
    case t40x60
    case custom

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .t54x80Photo: return "54 × 80 mm 原廠相片紙 (T54*80)"
        case .t50x80: return "50 × 80 mm 相片紙"
        case .t50x70: return "50 × 70 mm 標籤紙"
        case .t50x65: return "50 × 65 mm 相片紙"
        case .t50x50: return "50 × 50 mm 方形貼紙"
        case .t50x30: return "50 × 30 mm 標籤紙"
        case .t40x60: return "40 × 60 mm 標籤紙"
        case .custom: return "自訂尺寸"
        }
    }

    public var shortName: String {
        switch self {
        case .t54x80Photo: return "T54×80 相片紙"
        case .t50x80: return "50×80 mm"
        case .t50x70: return "50×70 mm"
        case .t50x65: return "50×65 mm"
        case .t50x50: return "50×50 mm"
        case .t50x30: return "50×30 mm"
        case .t40x60: return "40×60 mm"
        case .custom: return "自訂"
        }
    }

    public var defaultWidthMm: Double {
        switch self {
        case .t54x80Photo: return 54
        case .t50x80, .t50x70, .t50x65, .t50x50, .t50x30: return 50
        case .t40x60: return 40
        case .custom: return 50
        }
    }

    public var defaultHeightMm: Double {
        switch self {
        case .t54x80Photo: return 80
        case .t50x80: return 80
        case .t50x70: return 70
        case .t50x65: return 65
        case .t50x50: return 50
        case .t50x30: return 30
        case .t40x60: return 60
        case .custom: return 80
        }
    }

    /// Built-in pure-white top lead-in padding (in 300 dpi rows) to clear hardware registration crease.
    public var topRegistrationPaddingPx: Int {
        switch self {
        case .t54x80Photo:
            return 112
        case .t50x80, .t50x70, .t50x65, .t50x50, .t50x30, .t40x60, .custom:
            return 0
        }
    }
}

/// Persisted paper and printer output preferences (never stores any photo or patient data).
public struct LabelPaperConfig: Codable, Equatable, Sendable {
    public var preset: LabelPaperPreset = .t54x80Photo
    public var customWidthMm: Double = 50.0
    public var customHeightMm: Double = 80.0
    public var labelType: NiimbotLabelType = .blackMark
    public var autoApplyRfidLabelType: Bool = true
    public var renderMode: PrintRenderMode = .grayscale16
    public var density: Int = 3
    public var offsetYPx: Int = 0
    public var antiMoireEnabled: Bool = true

    private enum CodingKeys: String, CodingKey {
        case preset
        case customWidthMm
        case customHeightMm
        case labelType
        case autoApplyRfidLabelType
        case renderMode
        case density
        case offsetYPx
        case antiMoireEnabled
    }

    public init(
        preset: LabelPaperPreset = .t54x80Photo,
        customWidthMm: Double = 50.0,
        customHeightMm: Double = 80.0,
        labelType: NiimbotLabelType = .blackMark,
        autoApplyRfidLabelType: Bool = true,
        renderMode: PrintRenderMode = .grayscale16,
        density: Int = 3,
        offsetYPx: Int = 0,
        antiMoireEnabled: Bool = true
    ) {
        self.preset = preset
        self.customWidthMm = min(max(customWidthMm, B1ProSpecs.minWidthMm), B1ProSpecs.maxWidthMm)
        self.customHeightMm = min(max(customHeightMm, B1ProSpecs.minHeightMm), B1ProSpecs.maxHeightMm)
        self.labelType = labelType
        self.autoApplyRfidLabelType = autoApplyRfidLabelType
        self.renderMode = renderMode
        self.density = min(max(density, 1), 5)
        self.offsetYPx = min(max(offsetYPx, -120), 180)
        self.antiMoireEnabled = antiMoireEnabled
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let preset = try container.decodeIfPresent(LabelPaperPreset.self, forKey: .preset) ?? .t54x80Photo
        let customWidthMm = try container.decodeIfPresent(Double.self, forKey: .customWidthMm) ?? 50.0
        let customHeightMm = try container.decodeIfPresent(Double.self, forKey: .customHeightMm) ?? 80.0
        let labelType = try container.decodeIfPresent(NiimbotLabelType.self, forKey: .labelType) ?? .blackMark
        let autoApplyRfidLabelType = try container.decodeIfPresent(Bool.self, forKey: .autoApplyRfidLabelType) ?? true
        let renderMode = try container.decodeIfPresent(PrintRenderMode.self, forKey: .renderMode) ?? .grayscale16
        let density = try container.decodeIfPresent(Int.self, forKey: .density) ?? 3
        let offsetYPx = try container.decodeIfPresent(Int.self, forKey: .offsetYPx) ?? 0
        let antiMoireEnabled = try container.decodeIfPresent(Bool.self, forKey: .antiMoireEnabled) ?? true

        self.init(
            preset: preset,
            customWidthMm: customWidthMm,
            customHeightMm: customHeightMm,
            labelType: labelType,
            autoApplyRfidLabelType: autoApplyRfidLabelType,
            renderMode: renderMode,
            density: density,
            offsetYPx: offsetYPx,
            antiMoireEnabled: antiMoireEnabled
        )
    }

    public var widthMm: Double {
        if preset == .t54x80Photo {
            return preset.defaultWidthMm
        }
        let raw = preset == .custom ? customWidthMm : preset.defaultWidthMm
        return min(max(raw, B1ProSpecs.minWidthMm), B1ProSpecs.maxWidthMm)
    }

    public var heightMm: Double {
        let raw = preset == .custom ? customHeightMm : preset.defaultHeightMm
        return min(max(raw, B1ProSpecs.minHeightMm), B1ProSpecs.maxHeightMm)
    }

    /// Printhead axis width in pixels, clamped to B1 Pro's 576 px head and aligned to 8 px stride.
    public var widthPx: Int {
        switch preset {
        case .t54x80Photo, .t50x80, .t50x70, .t50x65, .t50x50, .t50x30:
            return B1ProSpecs.maxPrintheadWidthPx
        case .t40x60:
            return 472
        case .custom:
            let raw = floor(widthMm * B1ProSpecs.pxPerMm)
            let aligned = Int(floor(raw / 8.0)) * 8
            return min(B1ProSpecs.maxPrintheadWidthPx, max(16, aligned))
        }
    }

    /// Feed axis height in pixels at 300 dpi.
    public var heightPx: Int {
        switch preset {
        case .t54x80Photo:
            return 810
        case .t50x30:
            return 354
        case .t50x65:
            return 768
        case .t40x60:
            return 709
        case .t50x80, .t50x70, .t50x50, .custom:
            return max(16, Int((heightMm * B1ProSpecs.pxPerMm).rounded()))
        }
    }

    public var clampedDensity: Int {
        min(max(density, 1), 5)
    }

    public var clampedOffsetYPx: Int {
        min(max(offsetYPx, -120), 180)
    }

    public var effectiveTopOffsetPx: Int {
        preset.topRegistrationPaddingPx + clampedOffsetYPx
    }

    public var summaryBadgeText: String {
        let sizeText = preset == .custom
            ? "\(Int(widthMm.rounded()))×\(Int(heightMm.rounded())) mm"
            : preset.shortName
        return "\(sizeText) · \(renderMode.shortLabel)"
    }
}

/// Local-only storage for paper settings and remembered printer peripheral identifier.
public final class AppSettingsStore: ObservableObject {
    private enum Keys {
        static let paperConfig = "b1pro.paperConfig.v5"
        static let savedPrinterUUID = "b1pro.savedPrinterUUID.v1"
        static let savedPrinterName = "b1pro.savedPrinterName.v1"
    }

    @Published public var paperConfig: LabelPaperConfig {
        didSet { persistPaperConfig() }
    }

    @Published public private(set) var savedPrinterUUID: UUID?
    @Published public private(set) var savedPrinterName: String?

    private let defaults: UserDefaults

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: Keys.paperConfig),
           let decoded = try? JSONDecoder().decode(LabelPaperConfig.self, from: data) {
            self.paperConfig = decoded
        } else {
            self.paperConfig = LabelPaperConfig()
        }

        if let uuidString = defaults.string(forKey: Keys.savedPrinterUUID) {
            self.savedPrinterUUID = UUID(uuidString: uuidString)
        } else {
            self.savedPrinterUUID = nil
        }
        self.savedPrinterName = defaults.string(forKey: Keys.savedPrinterName)
    }

    public func rememberPrinter(uuid: UUID, name: String?) {
        savedPrinterUUID = uuid
        savedPrinterName = name
        defaults.set(uuid.uuidString, forKey: Keys.savedPrinterUUID)
        if let name {
            defaults.set(name, forKey: Keys.savedPrinterName)
        } else {
            defaults.removeObject(forKey: Keys.savedPrinterName)
        }
    }

    public func forgetSavedPrinter() {
        savedPrinterUUID = nil
        savedPrinterName = nil
        defaults.removeObject(forKey: Keys.savedPrinterUUID)
        defaults.removeObject(forKey: Keys.savedPrinterName)
    }

    private func persistPaperConfig() {
        if let data = try? JSONEncoder().encode(paperConfig) {
            defaults.set(data, forKey: Keys.paperConfig)
        }
    }
}
