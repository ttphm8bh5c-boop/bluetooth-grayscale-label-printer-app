import Accelerate
import CoreGraphics
import CoreImage
import CoreText
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// User crop, pan, zoom, and rotation parameters in preview space.
public struct CropTransform: Equatable, Sendable {
    public var scale: Double = 1.0          // 0.5 ... 6.0 (1.0 = aspect-fill)
    public var offsetX: Double = 0.0        // normalized fraction of preview width
    public var offsetY: Double = 0.0        // normalized fraction of preview height
    public var quarterTurns: Int = 0        // 0, 1, 2, 3 (clockwise 90° steps)

    public init(scale: Double = 1.0, offsetX: Double = 0.0, offsetY: Double = 0.0, quarterTurns: Int = 0) {
        self.scale = scale
        self.offsetX = offsetX
        self.offsetY = offsetY
        self.quarterTurns = quarterTurns
    }
}

/// 5 discrete tone presets for fast, repeatable thermal-paper grayscale tuning.
public enum ToneLevel: Int, CaseIterable, Identifiable, Sendable {
    case veryLight = -2
    case light = -1
    case standard = 0
    case dark = 1
    case veryDark = 2

    public var id: Int { rawValue }

    public var toneOffset: Double {
        switch self {
        case .veryLight: return -0.80
        case .light:     return -0.40
        case .standard:  return  0.00
        case .dark:      return  0.40
        case .veryDark:  return  0.80
        }
    }

    public var shortLabel: String {
        switch self {
        case .veryLight: return "最淺"
        case .light:     return "較淺"
        case .standard:  return "標準"
        case .dark:      return "較深"
        case .veryDark:  return "最深"
        }
    }
}

/// Adaptive high-contrast rendering style chosen from the luminance behind the caption box.
public enum PhotoCaptionStyle: Equatable, Sendable {
    case whiteText
    case blackText
    case whiteTextBlackOutline

    public var displayLabelZh: String {
        switch self {
        case .whiteText: return "黑底白字"
        case .blackText: return "白底黑字"
        case .whiteTextBlackOutline: return "灰底白字黑邊"
        }
    }
}

/// Image tone, anti-moiré, polarity, and caption options for 300 dpi thermal printing.
public struct ImageAdjustmentOptions: Equatable, Sendable {
    public var toneOffset: Double = 0.0     // -1.0 (較淺) ... +1.0 (較深)
    public var antiMoireEnabled: Bool = true
    public var invertColors: Bool = false
    public var captionText: String = ""

    public init(
        toneOffset: Double = 0.0,
        antiMoireEnabled: Bool = true,
        invertColors: Bool = false,
        captionText: String = ""
    ) {
        self.toneOffset = toneOffset
        self.antiMoireEnabled = antiMoireEnabled
        self.invertColors = invertColors
        self.captionText = captionText
    }
}

/// Cached post-crop, post-anti-moiré luminance buffer so tone, invert, and render-mode changes run instantaneously.
public struct PreparedLuminanceStage: Sendable {
    public let width: Int
    public let height: Int
    public let luminance: [Float]
    public let photoMask: [Bool]
}

/// Output rasterized print job paired with a 1:1 WYSIWYG grayscale preview image.
public struct ProcessedPrintOutput {
    public let widthPx: Int
    public let heightPx: Int
    public let previewCGImage: CGImage
    public let job: PrintRasterJob
    public let meanLuminance: Double        // 0.0 (black) ... 1.0 (white) of adjusted grayscale
    public let captionStyle: PhotoCaptionStyle?
}

/// Pure in-memory 300 dpi imaging pipeline for NIIMBOT B1 Pro (zero network or disk I/O).
public enum PhotoPrintProcessor {
    private static let srgbColorSpace: CGColorSpace =
        CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    private static let grayColorSpace: CGColorSpace = CGColorSpaceCreateDeviceGray()

    private static let bayer4x4: [[Float]] = [
        [0, 8, 2, 10],
        [12, 4, 14, 6],
        [3, 11, 1, 9],
        [15, 7, 13, 5],
    ]

    // MARK: - Public API

    public static func process(
        cgImage: CGImage,
        paperConfig: LabelPaperConfig,
        crop: CropTransform,
        adjustments: ImageAdjustmentOptions
    ) -> ProcessedPrintOutput? {
        guard let stage = prepareLuminanceStage(
            cgImage: cgImage,
            paperConfig: paperConfig,
            crop: crop,
            antiMoireEnabled: adjustments.antiMoireEnabled
        ) else {
            return nil
        }

        return applyToneAndFinalize(
            stage: stage,
            paperConfig: paperConfig,
            adjustments: adjustments
        )
    }

    /// Runs the geometry crop, optional 2D FFT anti-moiré filtering, and Lanczos resampling once per crop/paper state.
    public static func prepareLuminanceStage(
        cgImage: CGImage,
        paperConfig: LabelPaperConfig,
        crop: CropTransform,
        antiMoireEnabled: Bool
    ) -> PreparedLuminanceStage? {
        let targetW = paperConfig.widthPx
        let targetH = paperConfig.heightPx
        guard targetW > 0, targetH > 0, cgImage.width > 0, cgImage.height > 0 else {
            return nil
        }

        let geometry = CropGeometry(
            srcWidth: cgImage.width,
            srcHeight: cgImage.height,
            targetWidth: targetW,
            targetHeight: targetH,
            crop: crop
        )

        let luminance: [Float]?
        if antiMoireEnabled {
            luminance = renderAntiMoireAzimuthalFFT(cgImage: cgImage, geometry: geometry)
        } else {
            luminance = renderBilinearGrayscaleCGContext(cgImage: cgImage, geometry: geometry)
        }

        guard let buffer = luminance, buffer.count == targetW * targetH else {
            return nil
        }

        let photoMask = buildPhotoMask(geometry: geometry)
        return PreparedLuminanceStage(
            width: targetW,
            height: targetH,
            luminance: buffer,
            photoMask: photoMask
        )
    }

    /// Applies tone curve, optional inversion, dithering/quantization, and registration margin padding on a prepared stage.
    public static func applyToneAndFinalize(
        stage: PreparedLuminanceStage,
        paperConfig: LabelPaperConfig,
        adjustments: ImageAdjustmentOptions
    ) -> ProcessedPrintOutput? {
        guard stage.width > 0, stage.height > 0,
              stage.luminance.count == stage.width * stage.height,
              stage.photoMask.count == stage.luminance.count else {
            return nil
        }

        var buffer = stage.luminance
        applyPureWhiteAnchoredToneAdjustment(
            &buffer,
            photoMask: stage.photoMask,
            toneOffset: adjustments.toneOffset,
            invertColors: adjustments.invertColors
        )

        let captionStyle = drawTopRightCaptionIfNeeded(
            text: adjustments.captionText,
            into: &buffer,
            width: stage.width,
            height: stage.height
        )

        return finalizeOutput(
            luminance: buffer,
            width: stage.width,
            height: stage.height,
            renderMode: paperConfig.renderMode,
            topRegistrationShift: paperConfig.effectiveTopOffsetPx,
            captionStyle: captionStyle
        )
    }

    public static func makeTestPattern(paperConfig: LabelPaperConfig) -> ProcessedPrintOutput? {
        let width = paperConfig.widthPx
        let height = paperConfig.heightPx
        guard width >= 16, height >= 16 else { return nil }

        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width,
            space: grayColorSpace,
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else {
            return nil
        }

        // White background
        ctx.setFillColor(gray: 1.0, alpha: 1.0)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))

        ctx.setShouldAntialias(false)
        ctx.setFillColor(gray: 0.0, alpha: 1.0)

        // 2 px solid black outer border
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: 2))
        ctx.fill(CGRect(x: 0, y: height - 2, width: width, height: 2))
        ctx.fill(CGRect(x: 0, y: 0, width: 2, height: height))
        ctx.fill(CGRect(x: width - 2, y: 0, width: 2, height: height))

        // Corner alignment ticks (L-brackets inset by 8 px) and edge midpoint ticks
        let inset = 8
        let tickLen = max(10, min(28, min(width, height) / 10))
        let tickThick = 2
        ctx.fill(CGRect(x: inset, y: height - inset - tickThick, width: tickLen, height: tickThick))
        ctx.fill(CGRect(x: inset, y: height - inset - tickLen, width: tickThick, height: tickLen))
        ctx.fill(CGRect(x: width - inset - tickLen, y: height - inset - tickThick, width: tickLen, height: tickThick))
        ctx.fill(CGRect(x: width - inset - tickThick, y: height - inset - tickLen, width: tickThick, height: tickLen))
        ctx.fill(CGRect(x: inset, y: inset, width: tickLen, height: tickThick))
        ctx.fill(CGRect(x: inset, y: inset, width: tickThick, height: tickLen))
        ctx.fill(CGRect(x: width - inset - tickLen, y: inset, width: tickLen, height: tickThick))
        ctx.fill(CGRect(x: width - inset - tickThick, y: inset, width: tickThick, height: tickLen))

        let midTickLen = 8
        ctx.fill(CGRect(x: width / 2 - 1, y: height - 2 - midTickLen, width: 2, height: midTickLen))
        ctx.fill(CGRect(x: width / 2 - 1, y: 2, width: 2, height: midTickLen))
        ctx.fill(CGRect(x: 2, y: height / 2 - 1, width: midTickLen, height: 2))
        ctx.fill(CGRect(x: width - 2 - midTickLen, y: height / 2 - 1, width: midTickLen, height: 2))

        // Header text
        let marginX = max(18, width / 18)
        let contentW = max(32, width - marginX * 2)

        ctx.setShouldAntialias(true)
        let titleText = "NIIMBOT B1 PRO 300 DPI TEST"
        let modeText = paperConfig.renderMode == .grayscale16 ? "GRAY16" : "MONO1BIT"
        let subtitleText = "\(width)x\(height) px  \(modeText)  D\(paperConfig.clampedDensity)"

        let titleY = Double(height) - max(38.0, Double(height) * 0.11)
        let subtitleY = titleY - max(18.0, Double(height) * 0.055)
        drawFittedLine(titleText, in: ctx, x: Double(marginX), y: titleY, maxWidth: Double(contentW), baseFontSize: min(22.0, Double(height) * 0.065), bold: true)
        drawFittedLine(subtitleText, in: ctx, x: Double(marginX), y: subtitleY, maxWidth: Double(contentW), baseFontSize: min(15.0, Double(height) * 0.045), bold: false)

        // 16-step grayscale bar (0...15)
        ctx.setShouldAntialias(false)
        let barHeight = max(22, min(68, height / 6))
        let barBottom = max(Int(subtitleY) - barHeight - max(12, height / 24), inset + tickLen + 20)
        let barTop = min(barBottom + barHeight, Int(subtitleY) - 8)
        let actualBarH = max(14, barTop - barBottom)
        let stepW = Double(contentW) / 16.0

        for step in 0..<16 {
            let x0 = Int((Double(marginX) + Double(step) * stepW).rounded())
            let x1 = Int((Double(marginX) + Double(step + 1) * stepW).rounded())
            let gray = 1.0 - Double(step) / 15.0
            ctx.setFillColor(gray: gray, alpha: 1.0)
            ctx.fill(CGRect(x: x0, y: barBottom, width: max(1, x1 - x0), height: actualBarH))
        }
        ctx.setFillColor(gray: 0.0, alpha: 1.0)
        ctx.fill(CGRect(x: marginX, y: barBottom, width: contentW, height: 1))
        ctx.fill(CGRect(x: marginX, y: barBottom + actualBarH - 1, width: contentW, height: 1))
        ctx.fill(CGRect(x: marginX, y: barBottom, width: 1, height: actualBarH))
        ctx.fill(CGRect(x: marginX + contentW - 1, y: barBottom, width: 1, height: actualBarH))

        // 300 dpi line-pair resolution bars (1 px, 2 px, 4 px pitches)
        let lpBottom = inset + 12
        let lpTop = max(lpBottom + 16, barBottom - max(12, height / 24))
        let lpHeight = lpTop - lpBottom
        if lpHeight >= 12 {
            let pitches = [1, 2, 4]
            let gap = max(8, contentW / 24)
            let groupW = max(12, (contentW - gap * (pitches.count - 1)) / pitches.count)

            for (idx, pitch) in pitches.enumerated() {
                let gx = marginX + idx * (groupW + gap)
                let splitY = lpBottom + lpHeight / 2

                var x = gx
                var drawBlack = true
                while x < gx + groupW {
                    let stripeW = min(pitch, gx + groupW - x)
                    if drawBlack {
                        ctx.fill(CGRect(x: x, y: splitY + 2, width: stripeW, height: max(4, lpTop - splitY - 2)))
                    }
                    x += pitch
                    drawBlack.toggle()
                }

                var y = lpBottom
                drawBlack = true
                while y < splitY - 2 {
                    let stripeH = min(pitch, splitY - 2 - y)
                    if drawBlack {
                        ctx.fill(CGRect(x: gx, y: y, width: groupW, height: stripeH))
                    }
                    y += pitch
                    drawBlack.toggle()
                }
            }
        }

        guard let rawBytes = ctx.data else { return nil }
        let pixelCount = width * height
        let ptr = rawBytes.bindMemory(to: UInt8.self, capacity: pixelCount)
        var luminance = [Float](repeating: 1.0, count: pixelCount)
        for i in 0..<pixelCount {
            luminance[i] = Float(ptr[i]) / 255.0
        }

        return finalizeOutput(
            luminance: luminance,
            width: width,
            height: height,
            renderMode: paperConfig.renderMode,
            topRegistrationShift: paperConfig.effectiveTopOffsetPx
        )
    }

    #if canImport(UIKit)
    public static func normalizedCGImage(from image: UIImage) -> CGImage? {
        if image.imageOrientation == .up, let cg = image.cgImage {
            return cg
        }
        let pixelWidth = max(1, Int((image.size.width * image.scale).rounded()))
        let pixelHeight = max(1, Int((image.size.height * image.scale).rounded()))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1.0
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: pixelWidth, height: pixelHeight), format: format)
        let rendered = renderer.image { ctx in
            UIColor.white.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
            image.draw(in: CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        }
        return rendered.cgImage
    }
    #endif

    // MARK: - Crop Geometry

    private struct CropGeometry {
        let turns: Int
        let rotWidth: Int
        let rotHeight: Int
        let targetWidth: Int
        let targetHeight: Int
        let totalScale: Double
        let offsetX: Double
        let offsetY: Double
        /// Viewport rect in top-down rotated source coordinates.
        let cropLeft: Double
        let cropTop: Double
        let cropRight: Double
        let cropBottom: Double

        init(srcWidth: Int, srcHeight: Int, targetWidth: Int, targetHeight: Int, crop: CropTransform) {
            let normalizedTurns = ((crop.quarterTurns % 4) + 4) % 4
            self.turns = normalizedTurns
            if normalizedTurns % 2 == 0 {
                self.rotWidth = srcWidth
                self.rotHeight = srcHeight
            } else {
                self.rotWidth = srcHeight
                self.rotHeight = srcWidth
            }
            self.targetWidth = targetWidth
            self.targetHeight = targetHeight

            let rawScale = crop.scale.isFinite ? crop.scale : 1.0
            let clampedScale = min(max(rawScale, 0.5), 6.0)
            let safeOffsetX = crop.offsetX.isFinite ? crop.offsetX : 0.0
            let safeOffsetY = crop.offsetY.isFinite ? crop.offsetY : 0.0
            self.offsetX = safeOffsetX
            self.offsetY = safeOffsetY

            let rotW = Double(self.rotWidth)
            let rotH = Double(self.rotHeight)
            let tgtW = Double(targetWidth)
            let tgtH = Double(targetHeight)

            let baseFillScale = max(tgtW / rotW, tgtH / rotH)
            self.totalScale = baseFillScale * clampedScale

            let outCenterX = tgtW * 0.5 + safeOffsetX * tgtW
            let outCenterY = tgtH * 0.5 + safeOffsetY * tgtH
            let left = rotW * 0.5 - outCenterX / self.totalScale
            let top = rotH * 0.5 - outCenterY / self.totalScale
            self.cropLeft = left
            self.cropTop = top
            self.cropRight = left + tgtW / self.totalScale
            self.cropBottom = top + tgtH / self.totalScale
        }
    }

    // MARK: - Standard Bilinear CGContext Pipeline (antiMoireEnabled == false)

    private static func renderBilinearGrayscaleCGContext(
        cgImage: CGImage,
        geometry: CropGeometry
    ) -> [Float]? {
        let tgtW = geometry.targetWidth
        let tgtH = geometry.targetHeight
        let srcW = cgImage.width
        let srcH = cgImage.height

        var rgba = [UInt8](repeating: 255, count: tgtW * tgtH * 4)
        let drew = rgba.withUnsafeMutableBytes { ptr -> Bool in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: tgtW,
                      height: tgtH,
                      bitsPerComponent: 8,
                      bytesPerRow: tgtW * 4,
                      space: srgbColorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return false
            }

            ctx.interpolationQuality = .low
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: tgtW, height: tgtH))

            let outCenterX = Double(tgtW) * 0.5 + geometry.offsetX * Double(tgtW)
            let outCenterYBottomUp = Double(tgtH) * 0.5 - geometry.offsetY * Double(tgtH)
            ctx.translateBy(x: outCenterX, y: outCenterYBottomUp)
            ctx.scaleBy(x: geometry.totalScale, y: geometry.totalScale)

            switch geometry.turns {
            case 1: ctx.rotate(by: -CGFloat.pi / 2)
            case 2: ctx.rotate(by: CGFloat.pi)
            case 3: ctx.rotate(by: CGFloat.pi / 2)
            default: break
            }

            ctx.draw(
                cgImage,
                in: CGRect(
                    x: -CGFloat(srcW) * 0.5,
                    y: -CGFloat(srcH) * 0.5,
                    width: CGFloat(srcW),
                    height: CGFloat(srcH)
                )
            )
            return true
        }
        guard drew else { return nil }

        let count = tgtW * tgtH
        var luminance = [Float](repeating: 1.0, count: count)
        let inv255: Float = 1.0 / 255.0
        for i in 0..<count {
            let p = i * 4
            let r = Float(rgba[p])
            let g = Float(rgba[p + 1])
            let b = Float(rgba[p + 2])
            luminance[i] = (0.299 * r + 0.587 * g + 0.114 * b) * inv255
        }
        return luminance
    }

    // MARK: - Azimuthal-Baseline 2D FFT Anti-Moiré Pipeline (antiMoireEnabled == true)

    private static func renderAntiMoireAzimuthalFFT(
        cgImage: CGImage,
        geometry: CropGeometry
    ) -> [Float]? {
        let tgtW = geometry.targetWidth
        let tgtH = geometry.targetHeight
        let rotW = geometry.rotWidth
        let rotH = geometry.rotHeight
        let srcW = cgImage.width
        let srcH = cgImage.height

        // Extract only the visible crop intersection (with 2 px edge margin) in rotated source coords.
        let sx0 = max(0, Int(floor(geometry.cropLeft)) - 2)
        let sy0 = max(0, Int(floor(geometry.cropTop)) - 2)
        let sx1 = min(rotW, Int(ceil(geometry.cropRight)) + 2)
        let sy1 = min(rotH, Int(ceil(geometry.cropBottom)) + 2)

        guard sx1 > sx0, sy1 > sy0 else {
            return [Float](repeating: 1.0, count: tgtW * tgtH)
        }

        let visW = sx1 - sx0
        let visH = sy1 - sy0

        var rgba = [UInt8](repeating: 255, count: visW * visH * 4)
        let drew = rgba.withUnsafeMutableBytes { ptr -> Bool in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: visW,
                      height: visH,
                      bitsPerComponent: 8,
                      bytesPerRow: visW * 4,
                      space: srgbColorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return false
            }

            ctx.interpolationQuality = .none
            ctx.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            ctx.fill(CGRect(x: 0, y: 0, width: visW, height: visH))

            // In sub-canvas bottom-up coordinates, map rotated image center relative to (sx0, sy1).
            let cx = Double(rotW) * 0.5 - Double(sx0)
            let cy = Double(sy1) - Double(rotH) * 0.5
            ctx.translateBy(x: cx, y: cy)

            switch geometry.turns {
            case 1: ctx.rotate(by: -CGFloat.pi / 2)
            case 2: ctx.rotate(by: CGFloat.pi)
            case 3: ctx.rotate(by: CGFloat.pi / 2)
            default: break
            }

            ctx.draw(
                cgImage,
                in: CGRect(
                    x: -CGFloat(srcW) * 0.5,
                    y: -CGFloat(srcH) * 0.5,
                    width: CGFloat(srcW),
                    height: CGFloat(srcH)
                )
            )
            return true
        }
        guard drew else { return nil }

        // Convert to grayscale luminance (0.299R + 0.587G + 0.114B) to eliminate LCD RGB chroma moiré.
        let visCount = visW * visH
        var working = [Float](repeating: 1.0, count: visCount)
        let inv255: Float = 1.0 / 255.0
        for i in 0..<visCount {
            let p = i * 4
            let r = Float(rgba[p])
            let g = Float(rgba[p + 1])
            let b = Float(rgba[p + 2])
            working[i] = (0.299 * r + 0.587 * g + 0.114 * b) * inv255
        }

        var workingW = visW
        var workingH = visH

        // Cap longest edge to 1024 px via high-quality Lanczos before 2D FFT so FFT runs in ~35-50 ms
        // while preserving CRT scanlines (~5-8 px period at 1024 px).
        let maxEdge = max(workingW, workingH)
        if maxEdge > 1024 {
            let ratio = 1024.0 / Double(maxEdge)
            let cappedW = max(16, Int((Double(workingW) * ratio).rounded()))
            let cappedH = max(16, Int((Double(workingH) * ratio).rounded()))
            if let scaled = lanczosScalePlanarF(working, srcW: workingW, srcH: workingH, dstW: cappedW, dstH: cappedH) {
                working = scaled
                workingW = cappedW
                workingH = cappedH
            }
        }

        // Run Azimuthal-Baseline 2D FFT Automatic Notch Filter
        if workingW >= 16 && workingH >= 16 {
            working = removePeriodicMoireAzimuthalFFT(working, width: workingW, height: workingH)
        }

        // Compute scale from working buffer to exact (tgtW, tgtH)
        let sxRatio = Double(workingW) / Double(visW)
        let syRatio = Double(workingH) / Double(visH)
        var effScaleX = geometry.totalScale / sxRatio
        var effScaleY = geometry.totalScale / syRatio

        // If still downscaling strongly (< 0.5x, e.g. tiny custom label), pre-scale via Lanczos
        // so vImageAffineWarp_PlanarF stays in its >= 0.5x anti-aliased regime.
        let minEff = min(effScaleX, effScaleY)
        if minEff < 0.5 {
            let midW = max(2, Int(ceil(Double(workingW) * effScaleX * 2.0)))
            let midH = max(2, Int(ceil(Double(workingH) * effScaleY * 2.0)))
            if midW < workingW && midH < workingH,
               let preScaled = lanczosScalePlanarF(working, srcW: workingW, srcH: workingH, dstW: midW, dstH: midH) {
                working = preScaled
                effScaleX = effScaleX * Double(workingW) / Double(midW)
                effScaleY = effScaleY * Double(workingH) / Double(midH)
                workingW = midW
                workingH = midH
            }
        }

        let visLeftInOut = (Double(sx0) - geometry.cropLeft) * geometry.totalScale
        let visBottomInOut = (Double(sy1) - geometry.cropTop) * geometry.totalScale
        let tx = visLeftInOut
        let ty = Double(tgtH) - visBottomInOut

        var transform = vImage_AffineTransform(
            a: Float(effScaleX),
            b: 0,
            c: 0,
            d: Float(effScaleY),
            tx: Float(tx),
            ty: Float(ty)
        )

        var output = [Float](repeating: 1.0, count: tgtW * tgtH)
        let warpErr: vImage_Error = working.withUnsafeBytes { sPtr in
            output.withUnsafeMutableBytes { dPtr in
                var sBuf = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: sPtr.baseAddress!),
                    height: vImagePixelCount(workingH),
                    width: vImagePixelCount(workingW),
                    rowBytes: workingW * MemoryLayout<Float>.size
                )
                var dBuf = vImage_Buffer(
                    data: dPtr.baseAddress!,
                    height: vImagePixelCount(tgtH),
                    width: vImagePixelCount(tgtW),
                    rowBytes: tgtW * MemoryLayout<Float>.size
                )
                return vImageAffineWarp_PlanarF(
                    &sBuf,
                    &dBuf,
                    nil,
                    &transform,
                    1.0,
                    vImage_Flags(kvImageBackgroundColorFill | kvImageHighQualityResampling)
                )
            }
        }
        guard warpErr == kvImageNoError else { return nil }

        for i in 0..<output.count {
            output[i] = min(max(output[i], 0.0), 1.0)
        }

        // Gentle unsharp restore (radius 1.0, intensity 0.25) so ultrasound measurements stay legible.
        let blurred = gaussianBlurPlanarF(output, width: tgtW, height: tgtH, sigma: 1.0)
        let intensity: Float = 0.25
        for i in 0..<output.count {
            let sharpened = output[i] + intensity * (output[i] - blurred[i])
            output[i] = min(max(sharpened, 0.0), 1.0)
        }

        return output
    }

    private static func nextPow2(_ n: Int) -> Int {
        var p = 1
        while p < n { p <<= 1 }
        return p
    }

    /// Azimuthal-Baseline 2D FFT Notch Filter:
    /// Compares every frequency bin (fx, fy) against the radial median magnitude at the same normalized frequency r.
    /// Curved CRT scanlines & tilted LCD grids concentrate energy into narrow angular cones at mid/high r,
    /// standing out above the radial median and getting smoothly attenuated while preserving isotropic tissue & text.
    private static func removePeriodicMoireAzimuthalFFT(
        _ input: [Float],
        width: Int,
        height: Int
    ) -> [Float] {
        let fftW = nextPow2(width)
        let fftH = nextPow2(height)
        let log2W = vDSP_Length(round(log2(Double(fftW))))
        let log2H = vDSP_Length(round(log2(Double(fftH))))

        var real = [Float](repeating: 0, count: fftW * fftH)
        var imag = [Float](repeating: 0, count: fftW * fftH)

        // Mirror-pad to (fftW, fftH) to avoid step-edge border artifacts in FFT.
        for y in 0..<fftH {
            let sy: Int
            if y < height {
                sy = y
            } else {
                let over = y - height
                let rem = fftH - y
                sy = (over < rem) ? max(0, height - 1 - over) : min(height - 1, rem)
            }
            let srcRow = sy * width
            let dstRow = y * fftW
            for x in 0..<fftW {
                let sx: Int
                if x < width {
                    sx = x
                } else {
                    let over = x - width
                    let rem = fftW - x
                    sx = (over < rem) ? max(0, width - 1 - over) : min(width - 1, rem)
                }
                real[dstRow + x] = input[srcRow + sx]
            }
        }

        guard let setup = vDSP_create_fftsetup(max(log2W, log2H), FFTRadix(kFFTRadix2)) else {
            return input
        }
        defer { vDSP_destroy_fftsetup(setup) }

        real.withUnsafeMutableBufferPointer { rBuf in
            imag.withUnsafeMutableBufferPointer { iBuf in
                var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                vDSP_fft2d_zip(setup, &split, 1, 0, log2W, log2H, FFTDirection(kFFTDirection_Forward))
            }
        }

        let halfW = fftW / 2
        let halfH = fftH / 2
        var logMag = [Float](repeating: 0, count: fftW * fftH)

        let numRings = 256
        let maxNormR: Float = 0.72
        var ringSamples = [[Float]](repeating: [], count: numRings)

        for y in 0..<fftH {
            let fy = (y + halfH) % fftH
            let dy = Float(fy - halfH) / Float(fftH)
            let srcRow = y * fftW
            let dstRow = fy * fftW
            for x in 0..<fftW {
                let fx = (x + halfW) % fftW
                let re = real[srcRow + x]
                let im = imag[srcRow + x]
                let lm = log1pf(sqrtf(re * re + im * im))
                logMag[dstRow + fx] = lm

                if (fx & 1) == 0 && (fy & 1) == 0 {
                    let dx = Float(fx - halfW) / Float(fftW)
                    let r = sqrtf(dx * dx + dy * dy)
                    let ring = min(numRings - 1, Int((r / maxNormR) * Float(numRings)))
                    ringSamples[ring].append(lm)
                }
            }
        }

        var ringMedian = [Float](repeating: 0, count: numRings)
        var ringMAD = [Float](repeating: 0.5, count: numRings)
        for ring in 0..<numRings {
            var samples = ringSamples[ring]
            if samples.isEmpty { continue }
            samples.sort()
            ringMedian[ring] = samples[samples.count / 2]
            let p75 = samples[(samples.count * 3) / 4]
            let p25 = samples[samples.count / 4]
            ringMAD[ring] = max(0.35, (p75 - p25) * 0.74)
        }

        // 3x3 box smooth on logMag so coherent periodic peaks stand out over random noise.
        var smoothMag = logMag
        for fy in 1..<(fftH - 1) {
            let r0 = (fy - 1) * fftW
            let r1 = fy * fftW
            let r2 = (fy + 1) * fftW
            for fx in 1..<(fftW - 1) {
                let sum = logMag[r0 + fx - 1] + logMag[r0 + fx] + logMag[r0 + fx + 1]
                        + logMag[r1 + fx - 1] + logMag[r1 + fx] + logMag[r1 + fx + 1]
                        + logMag[r2 + fx - 1] + logMag[r2 + fx] + logMag[r2 + fx + 1]
                smoothMag[r1 + fx] = sum / 9.0
            }
        }

        let minNormFreq: Float = 0.045
        var mask = [Float](repeating: 1.0, count: fftW * fftH)
        for fy in 0..<fftH {
            let dy = Float(fy - halfH) / Float(fftH)
            let row = fy * fftW
            for fx in 0..<fftW {
                let dx = Float(fx - halfW) / Float(fftW)
                let r = sqrtf(dx * dx + dy * dy)
                if r < minNormFreq { continue }

                let ring = min(numRings - 1, Int((r / maxNormR) * Float(numRings)))
                let z = (smoothMag[row + fx] - ringMedian[ring]) / ringMAD[ring]
                if z > 2.2 {
                    let excess = z - 2.2
                    mask[row + fx] = expf(-excess * excess * 1.4)
                }
            }
        }

        // 3x3 min-erode so narrow 1-3 bin straight scanline spikes keep their core & leakage bins at 0
        // before the radius-4 shoulder blur.
        var maskEroded = mask
        for fy in 1..<(fftH - 1) {
            let r0 = (fy - 1) * fftW
            let r1 = fy * fftW
            let r2 = (fy + 1) * fftW
            for fx in 1..<(fftW - 1) {
                var m = mask[r1 + fx]
                if m < 1.0 { continue }
                m = min(m, min(mask[r0 + fx - 1], min(mask[r0 + fx], mask[r0 + fx + 1])))
                m = min(m, min(mask[r1 + fx - 1], mask[r1 + fx + 1]))
                m = min(m, min(mask[r2 + fx - 1], min(mask[r2 + fx], mask[r2 + fx + 1])))
                maskEroded[r1 + fx] = m
            }
        }

        // Separable mask blur (radius 4) to prevent spatial ringing around edges.
        let blurR = 4
        let invBlur = 1.0 / Float(2 * blurR + 1)
        var maskH = maskEroded
        for y in 0..<fftH {
            let row = y * fftW
            var sum: Float = 0
            for dx in -blurR...blurR {
                sum += maskEroded[row + min(max(dx, 0), fftW - 1)]
            }
            maskH[row] = sum * invBlur
            for x in 1..<fftW {
                sum += maskEroded[row + min(fftW - 1, x + blurR)] - maskEroded[row + max(0, x - blurR - 1)]
                maskH[row + x] = sum * invBlur
            }
        }
        var maskFinal = maskH
        for x in 0..<fftW {
            var sum: Float = 0
            for dy in -blurR...blurR {
                sum += maskH[min(max(dy, 0), fftH - 1) * fftW + x]
            }
            maskFinal[x] = sum * invBlur
            for y in 1..<fftH {
                sum += maskH[min(fftH - 1, y + blurR) * fftW + x] - maskH[max(0, y - blurR - 1) * fftW + x]
                maskFinal[y * fftW + x] = sum * invBlur
            }
        }

        // Enforce conjugate symmetry, keep eroded notch peaks pinned at 0, and protect DC (< 0.038).
        let protectRadius: Float = 0.038
        for y in 0..<fftH {
            let fy = (y + halfH) % fftH
            let symFy = (fftH - fy) % fftH
            let dy = Float(fy - halfH) / Float(fftH)
            let row = y * fftW
            for x in 0..<fftW {
                let fx = (x + halfW) % fftW
                let symFx = (fftW - fx) % fftW
                let dx = Float(fx - halfW) / Float(fftW)
                let r = sqrtf(dx * dx + dy * dy)
                let g1 = min(maskEroded[fy * fftW + fx], maskFinal[fy * fftW + fx])
                let g2 = min(maskEroded[symFy * fftW + symFx], maskFinal[symFy * fftW + symFx])
                let gain: Float = (r < protectRadius) ? 1.0 : min(g1, g2)
                real[row + x] *= gain
                imag[row + x] *= gain
            }
        }

        real.withUnsafeMutableBufferPointer { rBuf in
            imag.withUnsafeMutableBufferPointer { iBuf in
                var split = DSPSplitComplex(realp: rBuf.baseAddress!, imagp: iBuf.baseAddress!)
                vDSP_fft2d_zip(setup, &split, 1, 0, log2W, log2H, FFTDirection(kFFTDirection_Inverse))
            }
        }

        let invScale = 1.0 / Float(fftW * fftH)
        var out = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let srcRow = y * fftW
            let dstRow = y * width
            for x in 0..<width {
                out[dstRow + x] = min(max(real[srcRow + x] * invScale, 0.0), 1.0)
            }
        }
        return out
    }

    private static func lanczosScalePlanarF(
        _ input: [Float],
        srcW: Int,
        srcH: Int,
        dstW: Int,
        dstH: Int
    ) -> [Float]? {
        var output = [Float](repeating: 1.0, count: dstW * dstH)
        let err: vImage_Error = input.withUnsafeBytes { sPtr in
            output.withUnsafeMutableBytes { dPtr in
                var sBuf = vImage_Buffer(
                    data: UnsafeMutableRawPointer(mutating: sPtr.baseAddress!),
                    height: vImagePixelCount(srcH),
                    width: vImagePixelCount(srcW),
                    rowBytes: srcW * MemoryLayout<Float>.size
                )
                var dBuf = vImage_Buffer(
                    data: dPtr.baseAddress!,
                    height: vImagePixelCount(dstH),
                    width: vImagePixelCount(dstW),
                    rowBytes: dstW * MemoryLayout<Float>.size
                )
                return vImageScale_PlanarF(&sBuf, &dBuf, nil, vImage_Flags(kvImageHighQualityResampling))
            }
        }
        return err == kvImageNoError ? output : nil
    }

    private static func gaussianBlurPlanarF(
        _ input: [Float],
        width: Int,
        height: Int,
        sigma: Double
    ) -> [Float] {
        guard sigma > 0.05, width > 0, height > 0 else { return input }
        let radius = max(1, Int(ceil(sigma * 3.0)))
        var kernel = [Float](repeating: 0, count: radius * 2 + 1)
        var sum: Double = 0
        let twoSigmaSq = 2.0 * sigma * sigma
        for i in -radius...radius {
            let val = exp(-Double(i * i) / twoSigmaSq)
            kernel[i + radius] = Float(val)
            sum += val
        }
        let invSum = Float(1.0 / sum)
        for i in 0..<kernel.count {
            kernel[i] *= invSum
        }

        let kLen = UInt32(kernel.count)
        let rowBytes = width * MemoryLayout<Float>.size
        var temp = [Float](repeating: 0, count: width * height)
        var output = [Float](repeating: 0, count: width * height)

        let errH: vImage_Error = input.withUnsafeBytes { sPtr in
            temp.withUnsafeMutableBytes { tPtr in
                kernel.withUnsafeBufferPointer { kPtr in
                    var sBuf = vImage_Buffer(
                        data: UnsafeMutableRawPointer(mutating: sPtr.baseAddress!),
                        height: vImagePixelCount(height),
                        width: vImagePixelCount(width),
                        rowBytes: rowBytes
                    )
                    var tBuf = vImage_Buffer(
                        data: tPtr.baseAddress!,
                        height: vImagePixelCount(height),
                        width: vImagePixelCount(width),
                        rowBytes: rowBytes
                    )
                    return vImageConvolve_PlanarF(
                        &sBuf,
                        &tBuf,
                        nil,
                        0,
                        0,
                        kPtr.baseAddress!,
                        1,
                        kLen,
                        0.0,
                        vImage_Flags(kvImageEdgeExtend)
                    )
                }
            }
        }
        guard errH == kvImageNoError else { return input }

        let errV: vImage_Error = temp.withUnsafeBytes { tPtr in
            output.withUnsafeMutableBytes { dPtr in
                kernel.withUnsafeBufferPointer { kPtr in
                    var tBuf = vImage_Buffer(
                        data: UnsafeMutableRawPointer(mutating: tPtr.baseAddress!),
                        height: vImagePixelCount(height),
                        width: vImagePixelCount(width),
                        rowBytes: rowBytes
                    )
                    var dBuf = vImage_Buffer(
                        data: dPtr.baseAddress!,
                        height: vImagePixelCount(height),
                        width: vImagePixelCount(width),
                        rowBytes: rowBytes
                    )
                    return vImageConvolve_PlanarF(
                        &tBuf,
                        &dBuf,
                        nil,
                        0,
                        0,
                        kPtr.baseAddress!,
                        kLen,
                        1,
                        0.0,
                        vImage_Flags(kvImageEdgeExtend)
                    )
                }
            }
        }
        return errV == kvImageNoError ? output : input
    }

    // MARK: - White Padding Mask, Pure-White Anchored Tone & Margin Shift

    private static func buildPhotoMask(geometry: CropGeometry) -> [Bool] {
        let tgtW = geometry.targetWidth
        let tgtH = geometry.targetHeight
        let imgLeft = (0.0 - geometry.cropLeft) * geometry.totalScale
        let imgRight = (Double(geometry.rotWidth) - geometry.cropLeft) * geometry.totalScale
        let imgTop = (0.0 - geometry.cropTop) * geometry.totalScale
        let imgBottom = (Double(geometry.rotHeight) - geometry.cropTop) * geometry.totalScale

        let xStart = max(0, Int(ceil(imgLeft - 0.5)))
        let xEnd = min(tgtW, Int(floor(imgRight - 0.5)) + 1)
        let yStart = max(0, Int(ceil(imgTop - 0.5)))
        let yEnd = min(tgtH, Int(floor(imgBottom - 0.5)) + 1)

        if xStart == 0 && xEnd == tgtW && yStart == 0 && yEnd == tgtH {
            return [Bool](repeating: true, count: tgtW * tgtH)
        }

        var mask = [Bool](repeating: false, count: tgtW * tgtH)
        guard xEnd > xStart, yEnd > yStart else { return mask }
        for y in yStart..<yEnd {
            let row = y * tgtW
            for x in xStart..<xEnd {
                mask[row + x] = true
            }
        }
        return mask
    }

    private static func applyPureWhiteAnchoredToneAdjustment(
        _ buffer: inout [Float],
        photoMask: [Bool],
        toneOffset: Double,
        invertColors: Bool
    ) {
        let clampedTone = min(max(toneOffset.isFinite ? toneOffset : 0.0, -1.0), 1.0)
        let gamma = Float(pow(2.0, clampedTone * 1.15))

        for i in 0..<buffer.count {
            if !photoMask[i] {
                buffer[i] = 1.0
                continue
            }
            var l = min(max(buffer[i], 0.0), 1.0)
            if invertColors {
                l = 1.0 - l
            }
            buffer[i] = min(max(powf(l, gamma), 0.0), 1.0)
        }
    }

    // MARK: - Adaptive Top-Right Caption Overlay

    /// Classifies local background luminance samples `[0.0, 1.0]` into the highest-contrast text style.
    public static func classifyCaptionStyle(samples: [Float]) -> PhotoCaptionStyle {
        guard !samples.isEmpty else { return .whiteTextBlackOutline }

        let binCount = 64
        var hist = [Int](repeating: 0, count: binCount)
        var sum: Double = 0.0
        for raw in samples {
            let v = min(max(raw, 0.0), 1.0)
            sum += Double(v)
            let bin = min(binCount - 1, max(0, Int((v * Float(binCount - 1)).rounded())))
            hist[bin] += 1
        }

        let count = samples.count
        let meanLum = sum / Double(count)
        let p10Target = max(1, Int((Double(count) * 0.10).rounded(.up)))
        let p90Target = max(1, Int((Double(count) * 0.90).rounded(.up)))

        var cumulative = 0
        var p10Lum: Double = 0.0
        var p90Lum: Double = 1.0
        var foundP10 = false
        var foundP90 = false

        for bin in 0..<binCount {
            cumulative += hist[bin]
            let binLum = Double(bin) / Double(binCount - 1)
            if !foundP10 && cumulative >= p10Target {
                p10Lum = binLum
                foundP10 = true
            }
            if !foundP90 && cumulative >= p90Target {
                p90Lum = binLum
                foundP90 = true
                break
            }
        }

        if meanLum <= 0.28 && p90Lum <= 0.42 {
            return .whiteText
        }
        if meanLum >= 0.75 && p10Lum >= 0.58 {
            return .blackText
        }
        return .whiteTextBlackOutline
    }

    private static func drawTopRightCaptionIfNeeded(
        text: String,
        into buffer: inout [Float],
        width: Int,
        height: Int
    ) -> PhotoCaptionStyle? {
        let normalized = text
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "\r", with: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty, width > 0, height > 0, buffer.count == width * height else {
            return nil
        }

        let baseFontSize = min(max(Double(width) * 0.068, 22.0), 44.0)
        let minFontSize = 18.0
        let marginRight = max(18.0, floor(Double(width) * 0.038))
        let marginTop = max(18.0, floor(Double(height) * 0.028))
        let maxTextWidth = max(40.0, Double(width) * 0.72)

        func makeLine(size: Double) -> (CTLine, Double, CGFloat, CGFloat) {
            let font = CTFontCreateWithName("PingFangTC-Semibold" as CFString, size, nil)
            let attrs: [CFString: Any] = [
                kCTFontAttributeName: font,
                kCTForegroundColorFromContextAttributeName: kCFBooleanTrue as Any,
            ]
            let attrStr = CFAttributedStringCreate(nil, normalized as CFString, attrs as CFDictionary)!
            let line = CTLineCreateWithAttributedString(attrStr)
            var ascent: CGFloat = 0
            var descent: CGFloat = 0
            var leading: CGFloat = 0
            let lineWidth = CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
            return (line, lineWidth, ascent, descent)
        }

        var fontSize = baseFontSize
        var (line, lineWidth, ascent, descent) = makeLine(size: fontSize)
        if lineWidth > maxTextWidth && lineWidth > 0 {
            fontSize = max(minFontSize, fontSize * (maxTextWidth / lineWidth) * 0.96)
            (line, lineWidth, ascent, descent) = makeLine(size: fontSize)
        }

        let strokeWidth = max(6.0, (fontSize * 0.22).rounded())
        let outlinePad = ceil(strokeWidth * 0.5) + 4.0
        let effMarginRight = max(marginRight, outlinePad + 6.0)
        let effMarginTop = max(marginTop, outlinePad + 6.0)

        let drawX = max(outlinePad, Double(width) - effMarginRight - lineWidth)
        let topY = effMarginTop
        let bottomY = effMarginTop + Double(ascent + descent)
        let baselineY = Double(height) - effMarginTop - Double(ascent)

        // Sample local background luminance directly behind the padded text rect (top-down coordinates).
        let x0 = max(0, Int(floor(drawX - outlinePad)))
        let x1 = min(width, Int(ceil(drawX + lineWidth + outlinePad)))
        let y0 = max(0, Int(floor(topY - outlinePad)))
        let y1 = min(height, Int(ceil(bottomY + outlinePad)))

        var samples: [Float] = []
        if x1 > x0 && y1 > y0 {
            samples.reserveCapacity((x1 - x0) * (y1 - y0))
            for y in y0..<y1 {
                let row = y * width
                for x in x0..<x1 {
                    samples.append(buffer[row + x])
                }
            }
        }
        let style = classifyCaptionStyle(samples: samples)

        var rgba = [UInt8](repeating: 0, count: width * height * 4)
        let drew = rgba.withUnsafeMutableBytes { ptr -> Bool in
            guard let base = ptr.baseAddress,
                  let ctx = CGContext(
                      data: base,
                      width: width,
                      height: height,
                      bitsPerComponent: 8,
                      bytesPerRow: width * 4,
                      space: srgbColorSpace,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
                  ) else {
                return false
            }

            ctx.setShouldAntialias(true)
            ctx.setAllowsFontSmoothing(false)

            if style == .whiteTextBlackOutline {
                ctx.setTextDrawingMode(.stroke)
                ctx.setStrokeColor(red: 0.0, green: 0.0, blue: 0.0, alpha: 1.0)
                ctx.setLineWidth(strokeWidth)
                ctx.setLineJoin(.round)
                ctx.setLineCap(.round)
                ctx.textMatrix = .identity
                ctx.textPosition = CGPoint(x: drawX, y: baselineY)
                CTLineDraw(line, ctx)
            }

            let fillGray: CGFloat = (style == .blackText) ? 0.0 : 1.0
            ctx.setTextDrawingMode(.fill)
            ctx.setFillColor(red: fillGray, green: fillGray, blue: fillGray, alpha: 1.0)
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: drawX, y: baselineY)
            CTLineDraw(line, ctx)
            return true
        }
        guard drew else { return nil }

        let count = width * height
        let inv255: Float = 1.0 / 255.0
        for i in 0..<count {
            let p = i * 4
            let aByte = rgba[p + 3]
            if aByte == 0 {
                continue
            }
            if aByte == 255 {
                buffer[i] = Float(rgba[p]) * inv255
            } else {
                let a = Float(aByte) * inv255
                let premul = Float(rgba[p]) * inv255
                buffer[i] = min(max(premul + buffer[i] * (1.0 - a), 0.0), 1.0)
            }
        }

        return style
    }

    // MARK: - Quantization, Job Registration & WYSIWYG Preview

    private static func finalizeOutput(
        luminance: [Float],
        width: Int,
        height: Int,
        renderMode: PrintRenderMode,
        topRegistrationShift: Int,
        captionStyle: PhotoCaptionStyle? = nil
    ) -> ProcessedPrintOutput? {
        let count = width * height
        guard count > 0, luminance.count == count else { return nil }

        var sum: Double = 0.0
        for val in luminance {
            sum += Double(min(max(val, 0.0), 1.0))
        }
        let meanLum = min(max(sum / Double(count), 0.0), 1.0)

        let job: PrintRasterJob
        let previewBytes: [UInt8]

        switch renderMode {
        case .ditheredMono:
            let (packedBits, preview) = quantizeMonoSerpentine(luminance: luminance, width: width, height: height)
            let stride = (width + 7) / 8
            job = applyRegistrationShift(
                packedBits: packedBits,
                stride: stride,
                width: width,
                height: height,
                topShift: topRegistrationShift
            )
            previewBytes = preview

        case .grayscale16:
            let (levels, preview) = quantizeGray16BayerOrdered(luminance: luminance, width: width, height: height)
            job = applyRegistrationShift(
                levels: levels,
                width: width,
                height: height,
                topShift: topRegistrationShift
            )
            previewBytes = preview
        }

        guard let previewCG = makeGrayscalePreviewCGImage(bytes: previewBytes, width: width, height: height) else {
            return nil
        }

        return ProcessedPrintOutput(
            widthPx: width,
            heightPx: height,
            previewCGImage: previewCG,
            job: job,
            meanLuminance: meanLum,
            captionStyle: captionStyle
        )
    }

    private static func applyRegistrationShift(
        packedBits: [UInt8],
        stride: Int,
        width: Int,
        height: Int,
        topShift: Int
    ) -> PrintRasterJob {
        if topShift > 0 {
            var padded = [UInt8](repeating: 0, count: (height + topShift) * stride)
            padded.replaceSubrange((topShift * stride)..<padded.count, with: packedBits)
            return PrintRasterJob(width: width, height: height + topShift, payload: .mono1Bit(packedBits: padded))
        }
        if topShift < 0, height > 16 {
            let dropRows = min(height - 16, -topShift)
            let dropBytes = dropRows * stride
            var shifted = [UInt8](repeating: 0, count: height * stride)
            let keepBytes = packedBits.count - dropBytes
            shifted.replaceSubrange(0..<keepBytes, with: packedBits[dropBytes...])
            return PrintRasterJob(width: width, height: height, payload: .mono1Bit(packedBits: shifted))
        }
        return PrintRasterJob(width: width, height: height, payload: .mono1Bit(packedBits: packedBits))
    }

    private static func applyRegistrationShift(
        levels: [UInt8],
        width: Int,
        height: Int,
        topShift: Int
    ) -> PrintRasterJob {
        if topShift > 0 {
            var padded = [UInt8](repeating: 0, count: (height + topShift) * width)
            padded.replaceSubrange((topShift * width)..<padded.count, with: levels)
            return PrintRasterJob(width: width, height: height + topShift, payload: .gray16(levels: padded))
        }
        if topShift < 0, height > 16 {
            let dropRows = min(height - 16, -topShift)
            let dropPixels = dropRows * width
            var shifted = [UInt8](repeating: 0, count: height * width)
            let keepPixels = levels.count - dropPixels
            shifted.replaceSubrange(0..<keepPixels, with: levels[dropPixels...])
            return PrintRasterJob(width: width, height: height, payload: .gray16(levels: shifted))
        }
        return PrintRasterJob(width: width, height: height, payload: .gray16(levels: levels))
    }

    private static func quantizeMonoSerpentine(
        luminance: [Float],
        width: Int,
        height: Int
    ) -> (packedBits: [UInt8], previewBytes: [UInt8]) {
        var work = luminance
        let stride = (width + 7) / 8
        var packedBits = [UInt8](repeating: 0, count: stride * height)
        var previewBytes = [UInt8](repeating: 255, count: width * height)

        for y in 0..<height {
            let forward = (y % 2 == 0)
            let dir = forward ? 1 : -1
            let rowStart = y * width
            let rowByteStart = y * stride

            var x = forward ? 0 : (width - 1)
            for _ in 0..<width {
                let idx = rowStart + x
                let oldVal = min(max(work[idx], 0.0), 1.0)
                let isBlack = oldVal < 0.5
                let newVal: Float = isBlack ? 0.0 : 1.0

                if isBlack {
                    packedBits[rowByteStart + (x >> 3)] |= UInt8(0x80 >> (x & 7))
                    previewBytes[idx] = 0
                } else {
                    previewBytes[idx] = 255
                }

                let err = oldVal - newVal
                if err != 0.0 {
                    let nx = x + dir
                    if nx >= 0 && nx < width {
                        work[rowStart + nx] += err * (7.0 / 16.0)
                    }
                    if y + 1 < height {
                        let nextRowStart = (y + 1) * width
                        let bx = x - dir
                        if bx >= 0 && bx < width {
                            work[nextRowStart + bx] += err * (3.0 / 16.0)
                        }
                        work[nextRowStart + x] += err * (5.0 / 16.0)
                        if nx >= 0 && nx < width {
                            work[nextRowStart + nx] += err * (1.0 / 16.0)
                        }
                    }
                }

                x += dir
            }
        }

        return (packedBits, previewBytes)
    }

    private static func quantizeGray16BayerOrdered(
        luminance: [Float],
        width: Int,
        height: Int
    ) -> (levels: [UInt8], previewBytes: [UInt8]) {
        var levels = [UInt8](repeating: 0, count: width * height)
        var previewBytes = [UInt8](repeating: 255, count: width * height)

        for y in 0..<height {
            let rowStart = y * width
            let bayerRow = bayer4x4[y & 3]
            for x in 0..<width {
                let idx = rowStart + x
                let oldVal = min(max(luminance[idx], 0.0), 1.0)

                let levelInt: Int
                if oldVal >= 0.996 {
                    levelInt = 0
                } else if oldVal <= 0.004 {
                    levelInt = 15
                } else {
                    let offset = (bayerRow[x & 3] / 16.0 - 0.5) * 0.45
                    let scaled = (1.0 - oldVal) * 15.0 + offset
                    levelInt = min(max(Int(scaled.rounded()), 0), 15)
                }

                levels[idx] = UInt8(levelInt)
                previewBytes[idx] = UInt8(255 - levelInt * 17)
            }
        }

        return (levels, previewBytes)
    }

    private static func makeGrayscalePreviewCGImage(bytes: [UInt8], width: Int, height: Int) -> CGImage? {
        let data = Data(bytes)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(
            width: width,
            height: height,
            bitsPerComponent: 8,
            bitsPerPixel: 8,
            bytesPerRow: width,
            space: grayColorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
            provider: provider,
            decode: nil,
            shouldInterpolate: false,
            intent: .defaultIntent
        )
    }

    // MARK: - Test Chart Text Helper

    private static func drawFittedLine(
        _ text: String,
        in ctx: CGContext,
        x: Double,
        y: Double,
        maxWidth: Double,
        baseFontSize: Double,
        bold: Bool
    ) {
        let fontName: CFString = (bold ? "Helvetica-Bold" : "Helvetica") as CFString
        var fontSize = max(8.0, baseFontSize)
        let blackColor = CGColor(gray: 0.0, alpha: 1.0)

        func makeLine(size: Double) -> (CTLine, Double) {
            let font = CTFontCreateWithName(fontName, size, nil)
            let attrs: [NSAttributedString.Key: Any] = [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): blackColor,
            ]
            let attrStr = CFAttributedStringCreate(nil, text as CFString, attrs as CFDictionary)
            let line = CTLineCreateWithAttributedString(attrStr!)
            let lineWidth = CTLineGetTypographicBounds(line, nil, nil, nil)
            return (line, lineWidth)
        }

        var (line, lineWidth) = makeLine(size: fontSize)
        if lineWidth > maxWidth && lineWidth > 0 {
            fontSize = max(7.0, fontSize * (maxWidth / lineWidth) * 0.98)
            (line, lineWidth) = makeLine(size: fontSize)
        }

        let drawX = x + max(0.0, (maxWidth - lineWidth) * 0.5)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: drawX, y: y)
        CTLineDraw(line, ctx)
    }
}
