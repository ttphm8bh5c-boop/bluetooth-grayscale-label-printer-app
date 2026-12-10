import CoreGraphics
import CoreText
import Foundation

/// Visual layout style for 300 dpi thermal sticky-note printing.
public enum MemoNoteStyle: String, CaseIterable, Identifiable, Sendable {
    case framed = "framed"
    case lined = "lined"
    case checklist = "checklist"
    case minimal = "minimal"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .framed: return "框線便條"
        case .lined: return "橫線筆記"
        case .checklist: return "待辦清單"
        case .minimal: return "極簡純白"
        }
    }
}

/// Text scale presets tuned for 300 dpi thermal paper (`576 px` wide).
public enum MemoFontSize: String, CaseIterable, Identifiable, Sendable {
    case small = "small"
    case medium = "medium"
    case large = "large"
    case extraLarge = "extraLarge"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .small: return "小"
        case .medium: return "中"
        case .large: return "大"
        case .extraLarge: return "特大"
        }
    }

    public var bodyPointSize: CGFloat {
        switch self {
        case .small: return 26
        case .medium: return 34
        case .large: return 44
        case .extraLarge: return 58
        }
    }

    public var titlePointSize: CGFloat {
        switch self {
        case .small: return 34
        case .medium: return 44
        case .large: return 56
        case .extraLarge: return 70
        }
    }
}

/// Horizontal text alignment for sticky-note titles and body paragraphs.
public enum MemoTextAlignment: String, CaseIterable, Identifiable, Sendable {
    case leading = "leading"
    case center = "center"

    public var id: String { rawValue }

    public var displayName: String {
        switch self {
        case .leading: return "靠左"
        case .center: return "置中"
        }
    }

    var ctAlignment: CTTextAlignment {
        switch self {
        case .leading: return .left
        case .center: return .center
        }
    }
}

/// Complete sticky-note content and typography configuration.
public struct MemoNoteContent: Equatable, Sendable {
    public var title: String
    public var body: String
    public var showTimestamp: Bool
    public var style: MemoNoteStyle
    public var fontSize: MemoFontSize
    public var alignment: MemoTextAlignment

    public init(
        title: String = "",
        body: String = "",
        showTimestamp: Bool = true,
        style: MemoNoteStyle = .framed,
        fontSize: MemoFontSize = .medium,
        alignment: MemoTextAlignment = .leading
    ) {
        self.title = title
        self.body = body
        self.showTimestamp = showTimestamp
        self.style = style
        self.fontSize = fontSize
        self.alignment = alignment
    }
}

/// Rendered sticky-note bitmap paired with overflow metadata.
public struct MemoRenderResult {
    public let cgImage: CGImage
    public let didTruncate: Bool
}

/// Renders crisp 300 dpi grayscale sticky-note images directly via CoreGraphics and CoreText.
public enum MemoNoteRenderer {
    private static let graySpace: CGColorSpace = CGColorSpaceCreateDeviceGray()

    private static let timestampFormatter: DateFormatter = {
        let df = DateFormatter()
        df.locale = Locale(identifier: "zh_Hant_TW")
        df.dateFormat = "yyyy/MM/dd HH:mm"
        return df
    }()

    public static func render(
        content: MemoNoteContent,
        paperConfig: LabelPaperConfig,
        date: Date = Date()
    ) -> MemoRenderResult? {
        let width = max(64, paperConfig.widthPx)
        let height = max(64, paperConfig.heightPx)

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: graySpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }

        // Pure white paper background
        ctx.setFillColor(gray: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        let w = CGFloat(width)
        let h = CGFloat(height)
        let padX = max(24.0, floor(w * 0.052))
        let padY = max(24.0, floor(h * 0.042))
        let innerPaddingX: CGFloat = content.style == .framed ? 16.0 : 0.0
        let innerPaddingY: CGFloat = content.style == .framed ? 16.0 : 0.0

        // Optional outer sticky-note frame
        if content.style == .framed {
            let frameRect = CGRect(
                x: padX,
                y: padY,
                width: max(20, w - padX * 2),
                height: max(20, h - padY * 2)
            )
            let framePath = CGPath(
                roundedRect: frameRect,
                cornerWidth: 18,
                cornerHeight: 18,
                transform: nil
            )
            ctx.saveGState()
            ctx.addPath(framePath)
            ctx.setStrokeColor(gray: 0.12, alpha: 1.0)
            ctx.setLineWidth(3.0)
            ctx.strokePath()
            ctx.restoreGState()
        }

        let contentLeft = padX + innerPaddingX
        let contentRight = w - padX - innerPaddingX
        let contentWidth = max(40.0, contentRight - contentLeft)
        let contentBottom = padY + innerPaddingY
        var cursorTop = h - padY - innerPaddingY

        let trimmedTitle = content.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedBody = content.body.trimmingCharacters(in: .newlines)

        // Header timestamp
        if content.showTimestamp {
            let stampText = timestampFormatter.string(from: date)
            let stampFont = makeFont(name: "PingFangTC-Medium", size: 20)
            let stampAttr = makeAttributedString(
                stampText,
                font: stampFont,
                gray: 0.32,
                alignment: content.style == .framed ? .left : content.alignment.ctAlignment,
                lineSpacing: 2
            )
            let stampSize = measureAttributedString(stampAttr, maxWidth: contentWidth)
            let stampRect = CGRect(
                x: contentLeft,
                y: max(contentBottom, cursorTop - stampSize.height),
                width: contentWidth,
                height: stampSize.height
            )
            drawAttributedString(stampAttr, in: stampRect, context: ctx)
            cursorTop -= stampSize.height + 8
        }

        // Header title
        if !trimmedTitle.isEmpty {
            let titleFont = makeFont(name: "PingFangTC-Semibold", size: content.fontSize.titlePointSize)
            let titleAttr = makeAttributedString(
                trimmedTitle,
                font: titleFont,
                gray: 0.0,
                alignment: content.alignment.ctAlignment,
                lineSpacing: 4
            )
            let availableH = max(0, cursorTop - contentBottom)
            let measured = measureAttributedString(titleAttr, maxWidth: contentWidth)
            let drawH = min(availableH, ceil(measured.height))
            if drawH > 0 {
                let titleRect = CGRect(
                    x: contentLeft,
                    y: cursorTop - drawH,
                    width: contentWidth,
                    height: drawH
                )
                drawAttributedString(titleAttr, in: titleRect, context: ctx)
                cursorTop -= drawH + 10
            }
        }

        // Divider under header if header existed
        if content.showTimestamp || !trimmedTitle.isEmpty {
            if cursorTop > contentBottom + 12 {
                ctx.saveGState()
                ctx.setStrokeColor(gray: content.style == .minimal ? 0.65 : 0.25, alpha: 1.0)
                ctx.setLineWidth(2.0)
                ctx.move(to: CGPoint(x: contentLeft, y: cursorTop))
                ctx.addLine(to: CGPoint(x: contentRight, y: cursorTop))
                ctx.strokePath()
                ctx.restoreGState()
                cursorTop -= 14
            }
        }

        // Placeholder when note is completely empty
        if trimmedTitle.isEmpty && trimmedBody.isEmpty {
            let hintFont = makeFont(name: "PingFangTC-Regular", size: 28)
            let hintAttr = makeAttributedString(
                "請在右側輸入便條內容\n支援中文、待辦清單與多行自動排版",
                font: hintFont,
                gray: 0.55,
                alignment: .center,
                lineSpacing: 8
            )
            let hintSize = measureAttributedString(hintAttr, maxWidth: contentWidth)
            let midY = max(contentBottom, contentBottom + (cursorTop - contentBottom - hintSize.height) / 2.0)
            let hintRect = CGRect(x: contentLeft, y: midY, width: contentWidth, height: hintSize.height)
            drawAttributedString(hintAttr, in: hintRect, context: ctx)
            guard let cgImage = ctx.makeImage() else { return nil }
            return MemoRenderResult(cgImage: cgImage, didTruncate: false)
        }

        var didTruncate = false
        let bodyFont = makeFont(name: "PingFangTC-Medium", size: content.fontSize.bodyPointSize)
        let bodyLineSpacing = max(6.0, round(content.fontSize.bodyPointSize * 0.24))

        if !trimmedBody.isEmpty {
            if content.style == .checklist {
                didTruncate = drawChecklistBody(
                    trimmedBody,
                    font: bodyFont,
                    lineSpacing: bodyLineSpacing,
                    contentLeft: contentLeft,
                    contentWidth: contentWidth,
                    cursorTop: &cursorTop,
                    contentBottom: contentBottom,
                    context: ctx
                )
            } else {
                let remainingHeight = max(0.0, cursorTop - contentBottom)
                if remainingHeight < content.fontSize.bodyPointSize * 0.8 {
                    didTruncate = true
                } else {
                    let bodyAttr = makeAttributedString(
                        trimmedBody,
                        font: bodyFont,
                        gray: 0.0,
                        alignment: content.alignment.ctAlignment,
                        lineSpacing: bodyLineSpacing
                    )
                    let bodyRect = CGRect(
                        x: contentLeft,
                        y: contentBottom,
                        width: contentWidth,
                        height: remainingHeight
                    )
                    let framesetter = CTFramesetterCreateWithAttributedString(bodyAttr)
                    let framePath = CGPath(rect: bodyRect, transform: nil)
                    let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), framePath, nil)

                    if content.style == .lined {
                        drawRuledLines(
                            frame: frame,
                            frameRect: bodyRect,
                            font: bodyFont,
                            lineSpacing: bodyLineSpacing,
                            context: ctx
                        )
                    }

                    CTFrameDraw(frame, ctx)
                    let visible = CTFrameGetVisibleStringRange(frame)
                    if visible.location + visible.length < bodyAttr.length {
                        didTruncate = true
                    }
                }
            }
        } else if content.style == .lined {
            drawEmptyRuledLines(
                rect: CGRect(x: contentLeft, y: contentBottom, width: contentWidth, height: max(0, cursorTop - contentBottom)),
                pitch: ceil(CTFontGetAscent(bodyFont) + CTFontGetDescent(bodyFont) + bodyLineSpacing),
                context: ctx
            )
        }

        guard let cgImage = ctx.makeImage() else { return nil }
        return MemoRenderResult(cgImage: cgImage, didTruncate: didTruncate)
    }

    // MARK: - Checklist & Ruled Lines

    private static func drawChecklistBody(
        _ body: String,
        font: CTFont,
        lineSpacing: CGFloat,
        contentLeft: CGFloat,
        contentWidth: CGFloat,
        cursorTop: inout CGFloat,
        contentBottom: CGFloat,
        context: CGContext
    ) -> Bool {
        let rawLines = body.components(separatedBy: .newlines)
        let boxSize = min(34.0, max(22.0, round(CTFontGetSize(font) * 0.72)))
        let boxGap: CGFloat = 14.0
        let itemLeft = contentLeft + boxSize + boxGap
        let itemWidth = max(30.0, contentWidth - boxSize - boxGap)
        let itemGap = max(8.0, round(lineSpacing * 1.15))

        for rawLine in rawLines {
            let trimmed = rawLine.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                let blankStep = round(CTFontGetSize(font) * 0.55)
                cursorTop -= blankStep
                continue
            }

            let cleanedItem = stripChecklistPrefix(trimmed)
            let isChecked = rawLine.trimmingCharacters(in: .whitespaces).hasPrefix("[x]")
                || rawLine.trimmingCharacters(in: .whitespaces).hasPrefix("[X]")
                || rawLine.trimmingCharacters(in: .whitespaces).hasPrefix("☑")
                || rawLine.trimmingCharacters(in: .whitespaces).hasPrefix("✓")

            let itemAttr = makeAttributedString(
                cleanedItem,
                font: font,
                gray: 0.0,
                alignment: .left,
                lineSpacing: lineSpacing
            )
            let itemSize = measureAttributedString(itemAttr, maxWidth: itemWidth)
            let itemH = max(boxSize, ceil(itemSize.height))

            if cursorTop - itemH < contentBottom {
                return true
            }

            // Draw checkbox aligned vertically with the first line cap height
            let firstLineHeight = CTFontGetAscent(font) + CTFontGetDescent(font)
            let boxY = cursorTop - max(boxSize, (firstLineHeight + boxSize) * 0.5) + 2.0
            let boxRect = CGRect(x: contentLeft, y: boxY, width: boxSize, height: boxSize)
            let boxPath = CGPath(roundedRect: boxRect, cornerWidth: 5, cornerHeight: 5, transform: nil)

            context.saveGState()
            context.addPath(boxPath)
            context.setStrokeColor(gray: 0.0, alpha: 1.0)
            context.setLineWidth(2.4)
            context.strokePath()

            if isChecked {
                context.setLineCap(.round)
                context.setLineJoin(.round)
                context.move(to: CGPoint(x: boxRect.minX + boxSize * 0.22, y: boxRect.midY))
                context.addLine(to: CGPoint(x: boxRect.minX + boxSize * 0.44, y: boxRect.minY + boxSize * 0.24))
                context.addLine(to: CGPoint(x: boxRect.maxX - boxSize * 0.20, y: boxRect.maxY - boxSize * 0.22))
                context.strokePath()
            }
            context.restoreGState()

            let textRect = CGRect(
                x: itemLeft,
                y: cursorTop - itemH,
                width: itemWidth,
                height: itemH
            )
            drawAttributedString(itemAttr, in: textRect, context: context)
            cursorTop -= itemH + itemGap
        }

        return false
    }

    private static func stripChecklistPrefix(_ line: String) -> String {
        let prefixes = ["☐ ", "☑ ", "[ ] ", "[x] ", "[X] ", "- ", "* ", "• ", "・ "]
        for prefix in prefixes {
            if line.hasPrefix(prefix) {
                let stripped = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                return stripped.isEmpty ? " " : stripped
            }
        }
        return line
    }

    private static func drawRuledLines(
        frame: CTFrame,
        frameRect: CGRect,
        font: CTFont,
        lineSpacing: CGFloat,
        context: CGContext
    ) {
        let lines = CTFrameGetLines(frame) as? [CTLine] ?? []
        var origins = [CGPoint](repeating: .zero, count: lines.count)
        CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)

        let descent = CTFontGetDescent(font)
        let ruleOffset = max(4.0, descent * 0.75)
        var lastLineY = frameRect.maxY
        var pitches: [CGFloat] = []

        context.saveGState()
        context.setStrokeColor(gray: 0.72, alpha: 1.0)
        context.setLineWidth(1.5)

        for i in 0..<lines.count {
            let lineY = frameRect.origin.y + origins[i].y - ruleOffset
            if lineY >= frameRect.minY {
                context.move(to: CGPoint(x: frameRect.minX, y: lineY))
                context.addLine(to: CGPoint(x: frameRect.maxX, y: lineY))
            }
            if i > 0 {
                pitches.append(origins[i - 1].y - origins[i].y)
            }
            lastLineY = lineY
        }

        let fallbackPitch = ceil(CTFontGetAscent(font) + descent + lineSpacing + 2.0)
        let pitch = max(20.0, pitches.first ?? fallbackPitch)
        var y = lastLineY - pitch
        while y >= frameRect.minY {
            context.move(to: CGPoint(x: frameRect.minX, y: y))
            context.addLine(to: CGPoint(x: frameRect.maxX, y: y))
            y -= pitch
        }

        context.strokePath()
        context.restoreGState()
    }

    private static func drawEmptyRuledLines(rect: CGRect, pitch: CGFloat, context: CGContext) {
        guard rect.height > 20 else { return }
        let safePitch = max(22.0, pitch)
        context.saveGState()
        context.setStrokeColor(gray: 0.72, alpha: 1.0)
        context.setLineWidth(1.5)
        var y = rect.maxY - safePitch
        while y >= rect.minY {
            context.move(to: CGPoint(x: rect.minX, y: y))
            context.addLine(to: CGPoint(x: rect.maxX, y: y))
            y -= safePitch
        }
        context.strokePath()
        context.restoreGState()
    }

    // MARK: - CoreText Helpers

    private static func makeFont(name: String, size: CGFloat) -> CTFont {
        let font = CTFontCreateWithName(name as CFString, size, nil)
        return font
    }

    private static func makeAttributedString(
        _ string: String,
        font: CTFont,
        gray: CGFloat,
        alignment: CTTextAlignment,
        lineSpacing: CGFloat
    ) -> NSAttributedString {
        var align = alignment
        var spacing = lineSpacing
        let paragraphStyle: CTParagraphStyle = withUnsafePointer(to: &align) { alignPtr in
            withUnsafePointer(to: &spacing) { spacingPtr in
                let settings: [CTParagraphStyleSetting] = [
                    CTParagraphStyleSetting(
                        spec: .alignment,
                        valueSize: MemoryLayout<CTTextAlignment>.size,
                        value: alignPtr
                    ),
                    CTParagraphStyleSetting(
                        spec: .lineSpacingAdjustment,
                        valueSize: MemoryLayout<CGFloat>.size,
                        value: spacingPtr
                    ),
                ]
                return CTParagraphStyleCreate(settings, settings.count)
            }
        }
        let color = CGColor(gray: gray, alpha: 1.0)

        let attrs: [NSAttributedString.Key: Any] = [
            NSAttributedString.Key(kCTFontAttributeName as String): font,
            NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
            NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraphStyle,
        ]
        return NSAttributedString(string: string, attributes: attrs)
    }

    private static func measureAttributedString(_ attr: NSAttributedString, maxWidth: CGFloat) -> CGSize {
        let framesetter = CTFramesetterCreateWithAttributedString(attr)
        return CTFramesetterSuggestFrameSizeWithConstraints(
            framesetter,
            CFRange(location: 0, length: 0),
            nil,
            CGSize(width: maxWidth, height: .greatestFiniteMagnitude),
            nil
        )
    }

    private static func drawAttributedString(_ attr: NSAttributedString, in rect: CGRect, context: CGContext) {
        let framesetter = CTFramesetterCreateWithAttributedString(attr)
        let path = CGPath(rect: rect, transform: nil)
        let frame = CTFramesetterCreateFrame(framesetter, CFRange(location: 0, length: 0), path, nil)
        CTFrameDraw(frame, context)
    }
}
