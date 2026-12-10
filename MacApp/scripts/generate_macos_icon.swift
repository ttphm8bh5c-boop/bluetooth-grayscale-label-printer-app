import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

guard CommandLine.arguments.count >= 3 else {
    fputs("Usage: generate_macos_icon.swift <input_png> <output_iconset_dir>\n", stderr)
    exit(1)
}

let inputURL = URL(fileURLWithPath: CommandLine.arguments[1])
let outputDir = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)

guard let src = CGImageSourceCreateWithURL(inputURL as CFURL, nil),
      let sourceImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
    fputs("Failed to load source PNG at \(inputURL.path)\n", stderr)
    exit(1)
}

let masterSize = 1024
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
guard let masterCtx = CGContext(
    data: nil,
    width: masterSize,
    height: masterSize,
    bitsPerComponent: 8,
    bytesPerRow: masterSize * 4,
    space: colorSpace,
    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
) else {
    fputs("Failed to create master RGBA context\n", stderr)
    exit(1)
}

masterCtx.clear(CGRect(x: 0, y: 0, width: masterSize, height: masterSize))

// macOS Squircle silhouette: centered 824x824 rounded rect with soft downward shadow
let squircleRect = CGRect(x: 100, y: 100, width: 824, height: 824)
let squircleRadius: CGFloat = 185
let squirclePath = CGPath(
    roundedRect: squircleRect,
    cornerWidth: squircleRadius,
    cornerHeight: squircleRadius,
    transform: nil
)

masterCtx.saveGState()
masterCtx.setShadow(
    offset: CGSize(width: 0, height: -14),
    blur: 22,
    color: CGColor(red: 0, green: 0, blue: 0, alpha: 0.35)
)
masterCtx.addPath(squirclePath)
masterCtx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
masterCtx.fillPath()
masterCtx.restoreGState()

masterCtx.saveGState()
masterCtx.addPath(squirclePath)
masterCtx.clip()
masterCtx.interpolationQuality = .high
masterCtx.draw(sourceImage, in: squircleRect)
masterCtx.restoreGState()

// Subtle top inner rim highlight for macOS tactile finish
masterCtx.saveGState()
masterCtx.addPath(squirclePath)
masterCtx.setStrokeColor(CGColor(red: 1, green: 1, blue: 1, alpha: 0.22))
masterCtx.setLineWidth(2)
masterCtx.strokePath()
masterCtx.restoreGState()

guard let masterImage = masterCtx.makeImage() else {
    fputs("Failed to create master squircle CGImage\n", stderr)
    exit(1)
}

try FileManager.default.createDirectory(at: outputDir, withIntermediateDirectories: true)

let specs: [(name: String, px: Int)] = [
    ("icon_16x16.png", 16),
    ("icon_16x16@2x.png", 32),
    ("icon_32x32.png", 32),
    ("icon_32x32@2x.png", 64),
    ("icon_128x128.png", 128),
    ("icon_128x128@2x.png", 256),
    ("icon_256x256.png", 256),
    ("icon_256x256@2x.png", 512),
    ("icon_512x512.png", 512),
    ("icon_512x512@2x.png", 1024),
]

for spec in specs {
    guard let ctx = CGContext(
        data: nil,
        width: spec.px,
        height: spec.px,
        bitsPerComponent: 8,
        bytesPerRow: spec.px * 4,
        space: colorSpace,
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    ) else {
        fputs("Failed to create context for \(spec.name)\n", stderr)
        exit(1)
    }
    ctx.interpolationQuality = .high
    ctx.clear(CGRect(x: 0, y: 0, width: spec.px, height: spec.px))
    ctx.draw(masterImage, in: CGRect(x: 0, y: 0, width: spec.px, height: spec.px))

    guard let scaled = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(
              outputDir.appendingPathComponent(spec.name) as CFURL,
              UTType.png.identifier as CFString,
              1,
              nil
          ) else {
        fputs("Failed to write \(spec.name)\n", stderr)
        exit(1)
    }
    CGImageDestinationAddImage(dest, scaled, nil)
    guard CGImageDestinationFinalize(dest) else {
        fputs("Failed to finalize \(spec.name)\n", stderr)
        exit(1)
    }
}

print("Generated \(specs.count) macOS iconset PNGs in \(outputDir.path)")
