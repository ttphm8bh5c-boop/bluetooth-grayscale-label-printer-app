import CoreGraphics
import Foundation
import XCTest
@testable import B1ProPhotoPrinter

final class B1ProProtocolAndImagingTests: XCTestCase {

    // MARK: - Protocol Command Packets

    func testConnectPacketBytes() {
        let bytes = Array(NiimbotProtocolCodec.connectPacket().toBytes())
        XCTAssertEqual(bytes, [0x03, 0x55, 0x55, 0xC1, 0x01, 0x01, 0xC1, 0xAA, 0xAA])
    }

    func testControlCommandPackets() throws {
        let printStart = Array(NiimbotProtocolCodec.printStartV4Packet(totalPages: 1, pageColor: 0, speed: 1).toBytes())
        XCTAssertEqual(
            printStart,
            [0x55, 0x55, 0x01, 0x09, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x01, 0x00, 0x08, 0xAA, 0xAA]
        )

        let printStartGray = Array(NiimbotProtocolCodec.printStartV4Packet(totalPages: 1, pageColor: 3, speed: 0).toBytes())
        XCTAssertEqual(
            printStartGray,
            [0x55, 0x55, 0x01, 0x09, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x03, 0x00, 0x00, 0x0A, 0xAA, 0xAA]
        )

        // 945 = 0x03B1, 576 = 0x0240, copies = 0x0001
        let pageSize = Array(NiimbotProtocolCodec.setPageSizeV4Packet(rows: 945, cols: 576, copies: 1).toBytes())
        let expectedPageSizeChecksum: UInt8 = 0x13 ^ 0x0D ^ 0x03 ^ 0xB1 ^ 0x02 ^ 0x40 ^ 0x00 ^ 0x01
        XCTAssertEqual(
            pageSize,
            [
                0x55, 0x55, 0x13, 0x0D,
                0x03, 0xB1, 0x02, 0x40, 0x00, 0x01,
                0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
                expectedPageSizeChecksum, 0xAA, 0xAA
            ]
        )

        XCTAssertEqual(
            Array(NiimbotProtocolCodec.setDensityPacket(3).toBytes()),
            [0x55, 0x55, 0x21, 0x01, 0x03, 0x23, 0xAA, 0xAA]
        )
        XCTAssertEqual(NiimbotProtocolCodec.setDensityPacket(0).data, [1])
        XCTAssertEqual(NiimbotProtocolCodec.setDensityPacket(99).data, [5])

        XCTAssertEqual(NiimbotLabelType(rawValue: 2), .blackMark)
        XCTAssertEqual(NiimbotLabelType(rawValue: 10), .blackMarkGap)
        XCTAssertEqual(NiimbotLabelType.perforated.rawValue, 4)
        XCTAssertEqual(NiimbotLabelType.blackMark.rawValue, 2)
        XCTAssertEqual(NiimbotLabelType.blackMarkGap.rawValue, 10)

        let defaultConfig = LabelPaperConfig()
        XCTAssertEqual(defaultConfig.preset, .t54x80Photo)
        XCTAssertEqual(defaultConfig.widthMm, 54)
        XCTAssertEqual(defaultConfig.heightMm, 80)
        XCTAssertEqual(defaultConfig.widthPx, 576)
        XCTAssertEqual(defaultConfig.heightPx, 810)
        XCTAssertEqual(defaultConfig.preset.topRegistrationPaddingPx, 112)
        XCTAssertEqual(defaultConfig.effectiveTopOffsetPx, 112)
        XCTAssertEqual(defaultConfig.labelType, .blackMark)
        XCTAssertTrue(defaultConfig.autoApplyRfidLabelType)
        XCTAssertEqual(defaultConfig.renderMode, .grayscale16)
        XCTAssertEqual(defaultConfig.summaryBadgeText, "T54×80 相片紙 · 16灰階")
        XCTAssertEqual(LabelPaperPreset.allCases.first, .t54x80Photo)
        XCTAssertEqual(LabelPaperConfig(offsetYPx: -200).clampedOffsetYPx, -120)
        XCTAssertEqual(LabelPaperConfig(offsetYPx: 250).clampedOffsetYPx, 180)

        // Backward-compatible Codable decode when autoApplyRfidLabelType is absent
        let legacyJSON = Data(#"{"preset":"t50x80","labelType":1,"renderMode":"grayscale16","density":3,"offsetYPx":0,"antiMoireEnabled":true}"#.utf8)
        let decodedLegacy = try JSONDecoder().decode(LabelPaperConfig.self, from: legacyJSON)
        XCTAssertTrue(decodedLegacy.autoApplyRfidLabelType)
        XCTAssertEqual(decodedLegacy.labelType, .withGaps)

        let p50x65 = LabelPaperConfig(preset: .t50x65)
        XCTAssertEqual(p50x65.widthPx, 576)
        XCTAssertEqual(p50x65.heightPx, 768)

        XCTAssertEqual(
            Array(NiimbotProtocolCodec.setLabelTypePacket(.withGaps).toBytes()),
            [0x55, 0x55, 0x23, 0x01, 0x01, 0x23, 0xAA, 0xAA]
        )
        XCTAssertEqual(NiimbotProtocolCodec.setLabelTypePacket(.blackMark).data, [2])
        XCTAssertEqual(NiimbotProtocolCodec.setLabelTypePacket(.continuous).data, [3])
        XCTAssertEqual(NiimbotProtocolCodec.setLabelTypePacket(.perforated).data, [4])
        XCTAssertEqual(NiimbotProtocolCodec.setLabelTypePacket(.transparent).data, [5])
        XCTAssertEqual(NiimbotProtocolCodec.setLabelTypePacket(.blackMarkGap).data, [10])

        XCTAssertEqual(
            Array(NiimbotProtocolCodec.pageEndPacket().toBytes()),
            [0x55, 0x55, 0xE3, 0x01, 0x01, 0xE3, 0xAA, 0xAA]
        )
        XCTAssertEqual(
            Array(NiimbotProtocolCodec.printEndPacket().toBytes()),
            [0x55, 0x55, 0xF3, 0x01, 0x01, 0xF3, 0xAA, 0xAA]
        )
    }

    // MARK: - 1-bit Monochrome Row Encoding

    func testEncodeMonoRowsEmptyAndMaxRun200() {
        // 250 empty white rows of width 16 (stride = 2) -> split into 200 + 50
        let packed = [UInt8](repeating: 0, count: 2 * 250)
        let packets = NiimbotProtocolCodec.encodeMonoRows(packedBits: packed, width: 16, height: 250)
        XCTAssertEqual(packets.count, 2)

        guard case .standard(let p0) = packets[0], case .standard(let p1) = packets[1] else {
            return XCTFail("Expected standard 8-bit packets")
        }
        XCTAssertEqual(p0.command, NiimbotRequestCommand.printEmptyRow.rawValue)
        XCTAssertEqual(p0.data, [0x00, 0x00, 200])
        XCTAssertEqual(p1.command, NiimbotRequestCommand.printEmptyRow.rawValue)
        XCTAssertEqual(p1.data, [0x00, 200, 50])
    }

    func testEncodeMonoRowsTotalModePopcountLittleEndianAndRunSplit() {
        // Width 576 (stride = 72 bytes). All 0xFF => 576 black dots = 0x0240 -> LE [0x40, 0x02].
        // 205 identical rows -> split into run 200 + run 5.
        let stride = 72
        let rowBytes = [UInt8](repeating: 0xFF, count: stride)
        var packed: [UInt8] = []
        packed.reserveCapacity(stride * 205)
        for _ in 0..<205 {
            packed.append(contentsOf: rowBytes)
        }

        let packets = NiimbotProtocolCodec.encodeMonoRows(packedBits: packed, width: 576, height: 205)
        XCTAssertEqual(packets.count, 2)

        guard case .standard(let first) = packets[0], case .standard(let second) = packets[1] else {
            return XCTFail("Expected standard 8-bit packets")
        }

        XCTAssertEqual(first.command, NiimbotRequestCommand.printBitmapRow.rawValue)
        XCTAssertTrue(first.isOneWay)
        XCTAssertEqual(Array(first.data.prefix(6)), [0x00, 0x00, 0x00, 0x40, 0x02, 200])
        XCTAssertEqual(Array(first.data.dropFirst(6)), rowBytes)

        XCTAssertEqual(second.command, NiimbotRequestCommand.printBitmapRow.rawValue)
        XCTAssertEqual(Array(second.data.prefix(6)), [0x00, 200, 0x00, 0x40, 0x02, 5])
    }

    // MARK: - 16-level Grayscale Row Encoding (niimbluelib gray.test.ts vectors)

    func testGrayscaleEmptyRowsVector() {
        let pkt = NiimbotProtocolCodec.printGrayEmptyRowsPacket(row: 4, repeats: 2)
        XCTAssertEqual(pkt.command, NiimbotRequestCommand.printBitmapRowGray.rawValue)
        XCTAssertTrue(pkt.isOneWay)
        XCTAssertEqual(pkt.data, [0x84, 0x00, 0x04, 0x02, 0x00])
        XCTAssertEqual(
            Array(pkt.toBytes()),
            [0x55, 0x55, 0x8D, 0x00, 0x05, 0x84, 0x00, 0x04, 0x02, 0x00, 0x0A, 0xAA, 0xAA]
        )
    }

    func testGrayscaleRowWithoutRunsVector() {
        let pkt = NiimbotProtocolCodec.printGrayDataRowPacket(
            row: 0x0102,
            repeats: 1,
            packedRow: [0x12, 0x34, 0x56, 0x78]
        )
        XCTAssertEqual(pkt.command, NiimbotRequestCommand.printBitmapRowGray.rawValue)
        XCTAssertTrue(pkt.isOneWay)
        XCTAssertEqual(pkt.data, [0x86, 0x01, 0x02, 0x01, 0x00, 0x12, 0x34, 0x56, 0x78])
    }

    func testGrayscaleRowWith32DotsOfLevel5Vector() {
        let pkt = NiimbotProtocolCodec.printGrayDataRowPacket(
            row: 0,
            repeats: 1,
            packedRow: [UInt8](repeating: 0x55, count: 16)
        )
        XCTAssertEqual(pkt.data, [0x86, 0x00, 0x00, 0x01, 0x02, 0x20, 0x00, 0x55])
    }

    func testEncodeGray16Rows300RowSplitInto255And45() {
        // 300 identical empty rows (width = 2) -> 255 + 45
        let emptyLevels = [UInt8](repeating: 0, count: 2 * 300)
        let emptyPackets = NiimbotProtocolCodec.encodeGray16Rows(levels: emptyLevels, width: 2, height: 300)
        XCTAssertEqual(emptyPackets.count, 2)

        guard case .extended16(let e0) = emptyPackets[0],
              case .extended16(let e1) = emptyPackets[1] else {
            return XCTFail("Expected extended16 packets")
        }
        XCTAssertEqual(e0.data, [0x84, 0x00, 0x00, 0xFF, 0x00])
        XCTAssertEqual(e1.data, [0x84, 0x00, 0xFF, 0x2D, 0x00])

        // 300 identical non-empty rows (width = 2, [1, 2] -> packed 0x12) -> 255 + 45
        var nonEmptyLevels: [UInt8] = []
        nonEmptyLevels.reserveCapacity(2 * 300)
        for _ in 0..<300 {
            nonEmptyLevels.append(1)
            nonEmptyLevels.append(2)
        }
        let dataPackets = NiimbotProtocolCodec.encodeGray16Rows(levels: nonEmptyLevels, width: 2, height: 300)
        XCTAssertEqual(dataPackets.count, 2)

        guard case .extended16(let d0) = dataPackets[0],
              case .extended16(let d1) = dataPackets[1] else {
            return XCTFail("Expected extended16 packets")
        }
        XCTAssertEqual(d0.data, [0x86, 0x00, 0x00, 0xFF, 0x00, 0x12])
        XCTAssertEqual(d1.data, [0x86, 0x00, 0xFF, 0x2D, 0x00, 0x12])
    }

    // MARK: - BLE Chunking, Stream Parser, and Response Decoders

    func testChunkForBLE() {
        let payload = Data(0..<55)
        let chunks20 = NiimbotProtocolCodec.chunkForBLE(payload, maxChunkLength: 20)
        XCTAssertEqual(chunks20.map(\.count), [20, 20, 15])
        XCTAssertEqual(chunks20.reduce(Data(), +), payload)

        // Clamps maxChunkLength < 20 up to 20
        let chunksClamped = NiimbotProtocolCodec.chunkForBLE(payload, maxChunkLength: 8)
        XCTAssertEqual(chunksClamped.map(\.count), [20, 20, 15])

        // Exact fit returns single chunk
        let chunksLarge = NiimbotProtocolCodec.chunkForBLE(payload, maxChunkLength: 100)
        XCTAssertEqual(chunksLarge, [payload])
    }

    func testResponseParserSplitCoalescedAndResync() {
        let frame1: [UInt8] = [0x55, 0x55, 0xC2, 0x01, 0x01, 0xC2, 0xAA, 0xAA]
        let frame2: [UInt8] = [0x55, 0x55, 0x48, 0x02, 0x10, 0x01, 0x5B, 0xAA, 0xAA]

        let parser = NiimbotResponseParser()

        // Split across multiple notifications, including splitting between 0x55 and 0x55
        XCTAssertTrue(parser.append(Data([0xFF, 0x00, 0x55])).isEmpty)
        XCTAssertTrue(parser.append(Data([0x55, 0xC2, 0x01])).isEmpty)
        let parsedSplit = parser.append(Data([0x01, 0xC2, 0xAA, 0xAA]))
        XCTAssertEqual(parsedSplit, [NiimbotIncomingPacket(command: 0xC2, data: [0x01])])

        // Coalesced frames with a false 0x55 0x55 sync header ahead of frame1 + frame2
        var coalesced = Data([0x55, 0x55, 0x99, 0x01, 0x00, 0x00, 0x00])
        coalesced.append(contentsOf: frame1)
        coalesced.append(contentsOf: frame2)
        let parsedCoalesced = parser.append(coalesced)
        XCTAssertEqual(
            parsedCoalesced,
            [
                NiimbotIncomingPacket(command: 0xC2, data: [0x01]),
                NiimbotIncomingPacket(command: 0x48, data: [0x10, 0x01])
            ]
        )
    }

    func testModelIdHeartbeatPrintStatusAndRowCounterDecoders() {
        XCTAssertEqual(NiimbotProtocolCodec.decodeModelId(from48Data: [0x10, 0x01]), 4097)
        XCTAssertEqual(NiimbotProtocolCodec.decodeModelId(from48Data: [0x10, 0x00]), 4096)
        XCTAssertEqual(NiimbotProtocolCodec.decodeModelId(from48Data: [0x10]), 4096)
        XCTAssertNil(NiimbotProtocolCodec.decodeModelId(from48Data: []))

        let hbPayload: [UInt8] = [0x00, 0x00, 82, 31, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00]
        let hbReady = NiimbotProtocolCodec.decodeB1ProHeartbeat(
            command: NiimbotResponseCommand.heartbeatAdvanced2.rawValue,
            data: hbPayload,
            modelId: B1ProSpecs.modelId
        )
        XCTAssertEqual(hbReady?.chargePercent, 82)
        XCTAssertEqual(hbReady?.thermalRaw, 31)
        XCTAssertEqual(hbReady?.lidClosed, true)
        XCTAssertEqual(hbReady?.paperInserted, true)
        XCTAssertEqual(hbReady?.paperRfidOk, true)
        XCTAssertEqual(hbReady?.isReadyToPrint, true)

        var lidOpenPayload = hbPayload
        lidOpenPayload[4] = 0x01
        let hbLidOpen = NiimbotProtocolCodec.decodeB1ProHeartbeat(
            command: NiimbotResponseCommand.heartbeatAdvanced2.rawValue,
            data: lidOpenPayload,
            modelId: B1ProSpecs.modelId
        )
        XCTAssertEqual(hbLidOpen?.lidClosed, false)
        XCTAssertEqual(hbLidOpen?.isReadyToPrint, false)

        // Rejects non-B1-Pro model ID
        XCTAssertNil(
            NiimbotProtocolCodec.decodeB1ProHeartbeat(
                command: NiimbotResponseCommand.heartbeatAdvanced2.rawValue,
                data: hbPayload,
                modelId: B1ProSpecs.standardB1ModelId
            )
        )

        let status = NiimbotProtocolCodec.decodePrintStatus(fromB3Data: [0x00, 0x01, 95, 100, 0, 0, 0, 0, 0, 0x02])
        XCTAssertEqual(status, NiimbotPrintStatus(page: 1, printPercent: 95, feedPercent: 100, errorCode: 0x02))

        XCTAssertEqual(NiimbotProtocolCodec.decodeRowCounter(fromD3Data: [0x03, 0xB0]), 944)
        XCTAssertNil(NiimbotProtocolCodec.decodeRowCounter(fromD3Data: [0x03]))
    }

    func testDecodeRfidInfoFromRealB1ProCaptures() {
        // Roll A from protocol-v4.md lines 343-344 (41 bytes)
        var rollA: [UInt8] = [0x88, 0x1D, 0x15, 0xA4, 0xE1, 0x97, 0x00, 0x00]
        rollA.append(0x08)
        rollA.append(contentsOf: "11262111".utf8)
        rollA.append(0x10)
        rollA.append(contentsOf: "PC0G229321004571".utf8)
        rollA.append(contentsOf: [0x01, 0x14, 0x00, 0x06, 0x01, 0x00, 0xE6])

        let decodedA = NiimbotProtocolCodec.decodeRfidInfo(from1BData: rollA)
        XCTAssertEqual(
            decodedA,
            NiimbotRfidInfo(
                barcode: "11262111",
                serialNumber: "PC0G229321004571",
                printLimit: 276,
                usedPaper: 6,
                consumablesType: 1,
                capacity: 230
            )
        )

        // Roll B from protocol-v4.md lines 345-346 (41 bytes)
        var rollB: [UInt8] = [0x88, 0x1D, 0x19, 0x3C, 0x03, 0x13, 0x10, 0x80]
        rollB.append(0x08)
        rollB.append(contentsOf: "02272333".utf8)
        rollB.append(0x10)
        rollB.append(contentsOf: "PJ0H925674000473".utf8)
        rollB.append(contentsOf: [0x00, 0x78, 0x00, 0x03, 0x01, 0x00, 0x64])

        let decodedB = NiimbotProtocolCodec.decodeRfidInfo(from1BData: rollB)
        XCTAssertEqual(
            decodedB,
            NiimbotRfidInfo(
                barcode: "02272333",
                serialNumber: "PJ0H925674000473",
                printLimit: 120,
                usedPaper: 3,
                consumablesType: 1,
                capacity: 100
            )
        )

        // 1-byte absent tag or truncated/trailing bytes must return nil
        XCTAssertNil(NiimbotProtocolCodec.decodeRfidInfo(from1BData: [0x00]))
        XCTAssertNil(NiimbotProtocolCodec.decodeRfidInfo(from1BData: rollA + [0x00]))
    }

    // MARK: - PhotoPrintProcessor Imaging Tests

    func testAntiMoireReducesHighFrequencyGridVarianceWhenScalingDown() throws {
        // 1800x2400 1-pixel checkerboard (high spatial frequency grid) scaled to 576x945
        let gridImage = try makeCheckerboardCGImage(width: 1800, height: 2400, cellSize: 1)
        let config = LabelPaperConfig(preset: .t50x80, renderMode: .grayscale16, antiMoireEnabled: true)

        let withAntiMoire = try XCTUnwrap(
            PhotoPrintProcessor.process(
                cgImage: gridImage,
                paperConfig: config,
                crop: CropTransform(),
                adjustments: ImageAdjustmentOptions(toneOffset: 0, antiMoireEnabled: true)
            )
        )
        let withoutAntiMoire = try XCTUnwrap(
            PhotoPrintProcessor.process(
                cgImage: gridImage,
                paperConfig: config,
                crop: CropTransform(),
                adjustments: ImageAdjustmentOptions(toneOffset: 0, antiMoireEnabled: false)
            )
        )

        guard case .gray16(let filteredLevels) = withAntiMoire.job.payload,
              case .gray16(let unfilteredLevels) = withoutAntiMoire.job.payload else {
            return XCTFail("Expected gray16 job payloads")
        }

        let filteredVariance = levelVariance(filteredLevels)
        let unfilteredVariance = levelVariance(unfilteredLevels)
        XCTAssertGreaterThan(unfilteredVariance, 1.0, "Unfiltered periodic grid should retain aliasing variance")
        XCTAssertLessThan(
            filteredVariance,
            unfilteredVariance * 0.25,
            "Anti-moiré low-pass filtering should substantially reduce periodic grid variance (\(filteredVariance) vs \(unfilteredVariance))"
        )
    }

    func testAntiMoireAttenuatesHorizontalCRTScanlines() throws {
        // Synthetic horizontal CRT scanline image (period 6 px) at 1200x1600 scaled to 576x945
        let scanlineImage = try makeHorizontalScanlineCGImage(width: 1200, height: 1600, periodPx: 6)
        let config = LabelPaperConfig(preset: .t50x80, renderMode: .grayscale16, antiMoireEnabled: true)

        let filtered = try XCTUnwrap(
            PhotoPrintProcessor.process(
                cgImage: scanlineImage,
                paperConfig: config,
                crop: CropTransform(),
                adjustments: ImageAdjustmentOptions(toneOffset: 0, antiMoireEnabled: true)
            )
        )
        let unfiltered = try XCTUnwrap(
            PhotoPrintProcessor.process(
                cgImage: scanlineImage,
                paperConfig: config,
                crop: CropTransform(),
                adjustments: ImageAdjustmentOptions(toneOffset: 0, antiMoireEnabled: false)
            )
        )

        guard case .gray16(let filteredLevels) = filtered.job.payload,
              case .gray16(let unfilteredLevels) = unfiltered.job.payload else {
            return XCTFail("Expected gray16 job payloads")
        }

        let filteredVar = levelVariance(filteredLevels)
        let unfilteredVar = levelVariance(unfilteredLevels)
        XCTAssertGreaterThan(unfilteredVar, 1.0, "Unfiltered CRT scanlines should exhibit strong moiré variance")
        XCTAssertLessThan(
            filteredVar,
            unfilteredVar * 0.20,
            "2D FFT notch filter should dramatically attenuate horizontal CRT scanlines (\(filteredVar) vs \(unfilteredVar))"
        )
    }

    func testPureWhiteMarginsStaySpotlessUnderPositiveToneOffset() throws {
        // Dark gray photo zoomed out (scale = 0.5) so top/bottom/left/right margins are pure white padding
        let darkPhoto = try makeSolidCGImage(width: 600, height: 800, grayByte: 80)
        let config = LabelPaperConfig(preset: .t50x80, renderMode: .grayscale16)

        let out = try XCTUnwrap(
            PhotoPrintProcessor.process(
                cgImage: darkPhoto,
                paperConfig: config,
                crop: CropTransform(scale: 0.5, offsetX: 0, offsetY: 0, quarterTurns: 0),
                adjustments: ImageAdjustmentOptions(toneOffset: 0.7, antiMoireEnabled: true)
            )
        )

        guard case .gray16(let levels) = out.job.payload else {
            return XCTFail("Expected gray16 job payload")
        }

        let w = out.widthPx
        let h = out.heightPx
        // Top-most and bottom-most margin rows (well outside the 0.5x centered photo) must stay pure white (level 0)
        for y in 0..<40 {
            for x in 0..<w {
                XCTAssertEqual(levels[y * w + x], 0, "Top white margin speckled at (\(x), \(y))")
            }
        }
        for y in (h - 40)..<h {
            for x in 0..<w {
                XCTAssertEqual(levels[y * w + x], 0, "Bottom white margin speckled at (\(x), \(y))")
            }
        }

        // Also check ditheredMono mode with toneOffset = +0.7 keeps margins 0 (white)
        let monoConfig = LabelPaperConfig(preset: .t50x80, renderMode: .ditheredMono)
        let monoOut = try XCTUnwrap(
            PhotoPrintProcessor.process(
                cgImage: darkPhoto,
                paperConfig: monoConfig,
                crop: CropTransform(scale: 0.5, offsetX: 0, offsetY: 0, quarterTurns: 0),
                adjustments: ImageAdjustmentOptions(toneOffset: 0.7, antiMoireEnabled: true)
            )
        )
        guard case .mono1Bit(let bits) = monoOut.job.payload else {
            return XCTFail("Expected mono1Bit job payload")
        }
        let stride = w / 8
        for y in 0..<40 {
            for b in 0..<stride {
                XCTAssertEqual(bits[y * stride + b], 0, "Mono top margin speckled at row \(y) byte \(b)")
            }
        }
    }

    func testToneSliderShiftsLuminanceAndBlackDotCount() throws {
        let grayImage = try makeSolidCGImage(width: 300, height: 400, grayByte: 128)
        let config = LabelPaperConfig(preset: .t40x60, renderMode: .ditheredMono)

        let lighter = try XCTUnwrap(
            PhotoPrintProcessor.process(
                cgImage: grayImage,
                paperConfig: config,
                crop: CropTransform(),
                adjustments: ImageAdjustmentOptions(toneOffset: -0.5, antiMoireEnabled: true)
            )
        )
        let darker = try XCTUnwrap(
            PhotoPrintProcessor.process(
                cgImage: grayImage,
                paperConfig: config,
                crop: CropTransform(),
                adjustments: ImageAdjustmentOptions(toneOffset: 0.5, antiMoireEnabled: true)
            )
        )

        XCTAssertGreaterThan(lighter.meanLuminance, darker.meanLuminance + 0.08)

        guard case .mono1Bit(let lighterBits) = lighter.job.payload,
              case .mono1Bit(let darkerBits) = darker.job.payload else {
            return XCTFail("Expected mono1Bit payloads")
        }
        let lighterDots = lighterBits.reduce(0) { $0 + $1.nonzeroBitCount }
        let darkerDots = darkerBits.reduce(0) { $0 + $1.nonzeroBitCount }
        XCTAssertLessThan(lighterDots, darkerDots)
    }

    func testFiveStepTonePresetsMonotonicAndMatchesCachedPipeline() throws {
        XCTAssertEqual(ToneLevel.allCases.count, 5)
        XCTAssertEqual(
            ToneLevel.allCases,
            [.veryLight, .light, .standard, .dark, .veryDark]
        )

        let grayImage = try makeSolidCGImage(width: 300, height: 400, grayByte: 128)
        let config = LabelPaperConfig(preset: .t40x60, renderMode: .grayscale16)
        let crop = CropTransform()

        let stage = try XCTUnwrap(
            PhotoPrintProcessor.prepareLuminanceStage(
                cgImage: grayImage,
                paperConfig: config,
                crop: crop,
                antiMoireEnabled: true
            )
        )

        var previousLuminance = 2.0
        for level in ToneLevel.allCases {
            let adjustments = ImageAdjustmentOptions(
                toneOffset: level.toneOffset,
                antiMoireEnabled: true,
                invertColors: false
            )
            let direct = try XCTUnwrap(
                PhotoPrintProcessor.process(
                    cgImage: grayImage,
                    paperConfig: config,
                    crop: crop,
                    adjustments: adjustments
                )
            )
            let cached = try XCTUnwrap(
                PhotoPrintProcessor.applyToneAndFinalize(
                    stage: stage,
                    paperConfig: config,
                    adjustments: adjustments
                )
            )

            XCTAssertEqual(direct.meanLuminance, cached.meanLuminance, accuracy: 1e-9)
            guard case .gray16(let directLevels) = direct.job.payload,
                  case .gray16(let cachedLevels) = cached.job.payload else {
                return XCTFail("Expected gray16 job payloads")
            }
            XCTAssertEqual(directLevels, cachedLevels)
            XCTAssertLessThan(cached.meanLuminance, previousLuminance)
            previousLuminance = cached.meanLuminance
        }
    }

    func testMemoNoteRendererStylesOverflowAndPrintPipeline() throws {
        let t54 = LabelPaperConfig(preset: .t54x80Photo, renderMode: .grayscale16)
        for style in MemoNoteStyle.allCases {
            let content = MemoNoteContent(
                title: "測試便條",
                body: "- 第一項待辦事項\n- 第二項待辦事項\n第三行中文測試 ABC 123",
                showTimestamp: true,
                style: style,
                fontSize: .medium,
                alignment: .leading
            )
            let rendered = try XCTUnwrap(MemoNoteRenderer.render(content: content, paperConfig: t54))
            XCTAssertEqual(rendered.cgImage.width, 576)
            XCTAssertEqual(rendered.cgImage.height, 810)
            XCTAssertFalse(rendered.didTruncate, "Short note should not truncate for \(style)")

            let printOut = try XCTUnwrap(
                PhotoPrintProcessor.process(
                    cgImage: rendered.cgImage,
                    paperConfig: t54,
                    crop: CropTransform(),
                    adjustments: ImageAdjustmentOptions(toneOffset: ToneLevel.standard.toneOffset, antiMoireEnabled: false)
                )
            )
            XCTAssertGreaterThan(printOut.meanLuminance, 0.2)
            XCTAssertLessThan(printOut.meanLuminance, 0.999)
        }

        let overflowBody = (1...40).map { "第 \($0) 行超過高度的測試文字內容 ABC" }.joined(separator: "\n")
        let smallPaper = LabelPaperConfig(preset: .t50x30, renderMode: .ditheredMono)
        for style in [MemoNoteStyle.framed, .checklist] {
            let content = MemoNoteContent(title: "超長測試", body: overflowBody, showTimestamp: true, style: style, fontSize: .large)
            let rendered = try XCTUnwrap(MemoNoteRenderer.render(content: content, paperConfig: smallPaper))
            XCTAssertTrue(rendered.didTruncate, "Overflow text should report didTruncate = true for \(style)")
        }
    }

    func testPackRowStreamForBLEPreservesBytesAndReducesChunkCount() {
        let width = 576
        let height = 50
        var levels = [UInt8](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                levels[y * width + x] = UInt8((x * 7 + y * 3) % 16)
            }
        }

        let packets = NiimbotProtocolCodec.encodeGray16Rows(levels: levels, width: width, height: height)
        XCTAssertEqual(packets.count, height)

        let mtu = 185
        let packedChunks = NiimbotProtocolCodec.packRowStreamForBLE(packets, maxChunkLength: mtu)
        XCTAssertGreaterThan(packedChunks.count, 1)

        for chunk in packedChunks.dropLast() {
            XCTAssertEqual(chunk.count, mtu)
        }
        XCTAssertGreaterThanOrEqual(packedChunks.last?.count ?? 0, 1)
        XCTAssertLessThanOrEqual(packedChunks.last?.count ?? Int.max, mtu)

        var expectedStream = Data()
        var perPacketChunkCount = 0
        for pkt in packets {
            let bytes = pkt.toBytes()
            expectedStream.append(bytes)
            perPacketChunkCount += NiimbotProtocolCodec.chunkForBLE(bytes, maxChunkLength: mtu).count
        }

        var actualStream = Data()
        for chunk in packedChunks {
            actualStream.append(chunk)
        }

        XCTAssertEqual(actualStream, expectedStream)
        XCTAssertLessThan(packedChunks.count, perPacketChunkCount)
    }

    func testPortraitAndLandscapeRotationCropProducesExactDimensions() throws {
        let portraitSrc = try makeSolidCGImage(width: 600, height: 1000, grayByte: 160)
        let landscapeSrc = try makeSolidCGImage(width: 1200, height: 800, grayByte: 160)

        let configs = [
            LabelPaperConfig(preset: .t50x80, renderMode: .ditheredMono), // 576 x 945
            LabelPaperConfig(preset: .t50x30, renderMode: .grayscale16),  // 576 x 354
            LabelPaperConfig(preset: .t40x60, renderMode: .ditheredMono)  // 472 x 709
        ]

        for cfg in configs {
            XCTAssertLessThanOrEqual(cfg.widthPx, B1ProSpecs.maxPrintheadWidthPx)
            for turns in 0..<4 {
                for src in [portraitSrc, landscapeSrc] {
                    let out = try XCTUnwrap(
                        PhotoPrintProcessor.process(
                            cgImage: src,
                            paperConfig: cfg,
                            crop: CropTransform(scale: 1.25, offsetX: 0.1, offsetY: -0.1, quarterTurns: turns),
                            adjustments: ImageAdjustmentOptions()
                        )
                    )
                    XCTAssertEqual(out.widthPx, cfg.widthPx)
                    XCTAssertEqual(out.heightPx, cfg.heightPx)
                    XCTAssertEqual(out.job.width, cfg.widthPx)
                    XCTAssertEqual(out.job.height, cfg.heightPx)
                    XCTAssertEqual(out.previewCGImage.width, cfg.widthPx)
                    XCTAssertEqual(out.previewCGImage.height, cfg.heightPx)
                }
            }
        }
    }

    func testMakeTestPatternProducesValidMonoAndGray16Jobs() throws {
        let monoConfig = LabelPaperConfig(preset: .t50x80, renderMode: .ditheredMono)
        let monoOut = try XCTUnwrap(PhotoPrintProcessor.makeTestPattern(paperConfig: monoConfig))
        XCTAssertEqual(monoOut.widthPx, 576)
        XCTAssertEqual(monoOut.heightPx, 945)
        if case .mono1Bit(let packedBits) = monoOut.job.payload {
            XCTAssertEqual(packedBits.count, (576 / 8) * 945)
            XCTAssertGreaterThan(packedBits.reduce(0) { $0 + $1.nonzeroBitCount }, 1000)
        } else {
            XCTFail("Expected mono1Bit job for ditheredMono test pattern")
        }

        let grayConfig = LabelPaperConfig(preset: .t50x30, renderMode: .grayscale16)
        let grayOut = try XCTUnwrap(PhotoPrintProcessor.makeTestPattern(paperConfig: grayConfig))
        XCTAssertEqual(grayOut.widthPx, 576)
        XCTAssertEqual(grayOut.heightPx, 354)
        if case .gray16(let levels) = grayOut.job.payload {
            XCTAssertEqual(levels.count, 576 * 354)
            XCTAssertTrue(levels.contains { $0 >= 14 })
            XCTAssertTrue(levels.contains { $0 == 0 })
        } else {
            XCTFail("Expected gray16 job for grayscale16 test pattern")
        }
    }

    func testT54x80RegistrationLeadInPadding() throws {
        let darkPhoto = try makeSolidCGImage(width: 600, height: 800, grayByte: 40)
        let config = LabelPaperConfig() // .t54x80Photo, 576x810 preview, +112 lead-in -> 922 job height
        XCTAssertEqual(config.widthPx, 576)
        XCTAssertEqual(config.heightPx, 810)
        XCTAssertEqual(config.effectiveTopOffsetPx, 112)

        let out = try XCTUnwrap(
            PhotoPrintProcessor.process(
                cgImage: darkPhoto,
                paperConfig: config,
                crop: CropTransform(),
                adjustments: ImageAdjustmentOptions()
            )
        )
        XCTAssertEqual(out.previewCGImage.width, 576)
        XCTAssertEqual(out.previewCGImage.height, 810)
        XCTAssertEqual(out.job.width, 576)
        XCTAssertEqual(out.job.height, 922)

        guard case .gray16(let levels) = out.job.payload else {
            return XCTFail("Expected gray16 job payload")
        }
        XCTAssertEqual(levels.count, 576 * 922)
        // First 112 rows must be pure white (level 0)
        for idx in 0..<(112 * 576) {
            XCTAssertEqual(levels[idx], 0, "Expected pure-white lead-in at pixel \(idx)")
        }
    }

    func testSupportedProModelsAndB21ProHeartbeat() {
        XCTAssertEqual(SupportedProModel.from(modelId: 4097), .b1Pro)
        XCTAssertEqual(SupportedProModel.from(modelId: 785), .b21Pro)
        XCTAssertNil(SupportedProModel.from(modelId: 4096)) // Standard 203 dpi B1
        XCTAssertNil(SupportedProModel.from(modelId: 768))  // Standard 203 dpi B21

        XCTAssertTrue(B1ProSpecs.matchesSupportedAdvertisedName("B1 Pro-1234"))
        XCTAssertTrue(B1ProSpecs.matchesSupportedAdvertisedName("b21_pro-abcd"))
        XCTAssertFalse(B1ProSpecs.matchesSupportedAdvertisedName("D110-9999"))

        let b21Adv2Percent = NiimbotProtocolCodec.decodeB1ProHeartbeat(
            command: NiimbotResponseCommand.heartbeatAdvanced2.rawValue,
            data: [0x1F, 0x50, 80, 0x48, 0x00, 0x00, 0x01, 0x00, 0x00],
            modelId: 785
        )
        XCTAssertEqual(b21Adv2Percent?.chargePercent, 80)
        XCTAssertEqual(b21Adv2Percent?.lidClosed, true)
        XCTAssertEqual(b21Adv2Percent?.paperInserted, true)

        // Verify B21 Pro / B1 Pro 0...4 bar encoding in 0xD9 (Advanced2)
        for (modelId, bars, expectedPct) in [(UInt16(785), UInt8(4), 100), (UInt16(785), UInt8(3), 75), (UInt16(4097), UInt8(4), 100)] {
            let hb = NiimbotProtocolCodec.decodeB1ProHeartbeat(
                command: NiimbotResponseCommand.heartbeatAdvanced2.rawValue,
                data: [0x1F, 0x50, bars, 0x48, 0x00, 0x00, 0x01, 0x00, 0x00],
                modelId: modelId
            )
            XCTAssertEqual(hb?.chargePercent, expectedPct)
        }

        let b21Adv1 = NiimbotProtocolCodec.decodeB1ProHeartbeat(
            command: NiimbotResponseCommand.heartbeatAdvanced1.rawValue,
            data: [0, 0, 0, 0, 0, 0, 0, 0, 0, 0x00, 3, 0x00, 0x01],
            modelId: 785
        )
        XCTAssertEqual(b21Adv1?.chargePercent, 75)
        XCTAssertEqual(b21Adv1?.lidClosed, true)
        XCTAssertEqual(b21Adv1?.paperInserted, true)
    }

    func testAdaptiveTopRightCaptionContrastAndPlacement() throws {
        let config = LabelPaperConfig(preset: .t50x80, renderMode: .grayscale16, antiMoireEnabled: false)
        let darkImage = try makeSolidCGImage(width: 576, height: 945, grayByte: 15)
        let whiteImage = try makeSolidCGImage(width: 576, height: 945, grayByte: 245)
        let grayImage = try makeSolidCGImage(width: 576, height: 945, grayByte: 128)

        // 1. Empty / whitespace caption leaves output bit-identical
        let baseOut = try XCTUnwrap(
            PhotoPrintProcessor.process(
                cgImage: grayImage,
                paperConfig: config,
                crop: CropTransform(),
                adjustments: ImageAdjustmentOptions()
            )
        )
        let emptyCaptionOut = try XCTUnwrap(
            PhotoPrintProcessor.process(
                cgImage: grayImage,
                paperConfig: config,
                crop: CropTransform(),
                adjustments: ImageAdjustmentOptions(captionText: "   \n  ")
            )
        )
        XCTAssertNil(emptyCaptionOut.captionStyle)
        guard case .gray16(let baseLevels) = baseOut.job.payload,
              case .gray16(let emptyLevels) = emptyCaptionOut.job.payload else {
            return XCTFail("Expected gray16 payloads for empty caption comparison")
        }
        XCTAssertEqual(baseLevels, emptyLevels)

        // 2. Dark background -> pure white text in top-right, bottom-left stays dark
        let darkOut = try XCTUnwrap(
            PhotoPrintProcessor.process(
                cgImage: darkImage,
                paperConfig: config,
                crop: CropTransform(),
                adjustments: ImageAdjustmentOptions(antiMoireEnabled: false, captionText: "王小明")
            )
        )
        XCTAssertEqual(darkOut.captionStyle, .whiteText)
        guard case .gray16(let darkLevels) = darkOut.job.payload else {
            return XCTFail("Expected gray16 payload for dark caption test")
        }
        var darkTopRightPureWhite = 0
        for y in 0..<(darkOut.heightPx / 4) {
            for x in (darkOut.widthPx / 2)..<darkOut.widthPx {
                if darkLevels[y * darkOut.widthPx + x] == 0 {
                    darkTopRightPureWhite += 1
                }
            }
        }
        XCTAssertGreaterThan(darkTopRightPureWhite, 80, "Dark background caption must render pure white glyphs in top-right")
        for y in (darkOut.heightPx * 3 / 4)..<darkOut.heightPx {
            for x in 0..<(darkOut.widthPx / 3) {
                XCTAssertGreaterThanOrEqual(darkLevels[y * darkOut.widthPx + x], 12, "Bottom-left must remain dark")
            }
        }

        // 3. White background -> pure black text in top-right, bottom-left stays white
        let whiteOut = try XCTUnwrap(
            PhotoPrintProcessor.process(
                cgImage: whiteImage,
                paperConfig: config,
                crop: CropTransform(),
                adjustments: ImageAdjustmentOptions(antiMoireEnabled: false, captionText: "王小明")
            )
        )
        XCTAssertEqual(whiteOut.captionStyle, .blackText)
        guard case .gray16(let whiteLevels) = whiteOut.job.payload else {
            return XCTFail("Expected gray16 payload for white caption test")
        }
        var whiteTopRightPureBlack = 0
        for y in 0..<(whiteOut.heightPx / 4) {
            for x in (whiteOut.widthPx / 2)..<whiteOut.widthPx {
                if whiteLevels[y * whiteOut.widthPx + x] == 15 {
                    whiteTopRightPureBlack += 1
                }
            }
        }
        XCTAssertGreaterThan(whiteTopRightPureBlack, 80, "White background caption must render pure black glyphs in top-right")
        for y in (whiteOut.heightPx * 3 / 4)..<whiteOut.heightPx {
            for x in 0..<(whiteOut.widthPx / 3) {
                XCTAssertLessThanOrEqual(whiteLevels[y * whiteOut.widthPx + x], 1, "Bottom-left must remain near-white (grayByte 245)")
            }
        }

        // 4. Mid-gray background -> white fill + bold black outline in top-right
        let grayOut = try XCTUnwrap(
            PhotoPrintProcessor.process(
                cgImage: grayImage,
                paperConfig: config,
                crop: CropTransform(),
                adjustments: ImageAdjustmentOptions(antiMoireEnabled: false, captionText: "王小明")
            )
        )
        XCTAssertEqual(grayOut.captionStyle, .whiteTextBlackOutline)
        guard case .gray16(let grayLevels) = grayOut.job.payload else {
            return XCTFail("Expected gray16 payload for gray caption test")
        }
        var grayTopRightPureWhite = 0
        var grayTopRightPureBlack = 0
        for y in 0..<(grayOut.heightPx / 4) {
            for x in (grayOut.widthPx / 2)..<grayOut.widthPx {
                let lv = grayLevels[y * grayOut.widthPx + x]
                if lv == 0 { grayTopRightPureWhite += 1 }
                if lv == 15 { grayTopRightPureBlack += 1 }
            }
        }
        XCTAssertGreaterThan(grayTopRightPureWhite, 60, "Gray background caption must contain pure white glyph fill")
        XCTAssertGreaterThan(grayTopRightPureBlack, 60, "Gray background caption must contain pure black outline")

        // 5. Mixed half-black/half-white background -> whiteTextBlackOutline
        XCTAssertEqual(
            PhotoPrintProcessor.classifyCaptionStyle(samples: [0.05, 0.05, 0.95, 0.95]),
            .whiteTextBlackOutline
        )

        // 6. 1-bit monochrome mode + caption on white background places black dots in top-right
        let monoConfig = LabelPaperConfig(preset: .t50x80, renderMode: .ditheredMono, antiMoireEnabled: false)
        let monoOut = try XCTUnwrap(
            PhotoPrintProcessor.process(
                cgImage: whiteImage,
                paperConfig: monoConfig,
                crop: CropTransform(),
                adjustments: ImageAdjustmentOptions(antiMoireEnabled: false, captionText: "王小明")
            )
        )
        XCTAssertEqual(monoOut.captionStyle, .blackText)
        guard case .mono1Bit(let monoBits) = monoOut.job.payload else {
            return XCTFail("Expected mono1Bit payload for mono caption test")
        }
        let stride = monoOut.widthPx / 8
        var monoTopRightDots = 0
        for y in 0..<(monoOut.heightPx / 4) {
            for b in (stride / 2)..<stride {
                monoTopRightDots += monoBits[y * stride + b].nonzeroBitCount
            }
        }
        XCTAssertGreaterThan(monoTopRightDots, 80, "Mono mode caption must render contrasting black dots in top-right")

        // 7. Long caption auto-shrinks cleanly without crashing or overflowing bounds
        let longOut = try XCTUnwrap(
            PhotoPrintProcessor.process(
                cgImage: grayImage,
                paperConfig: config,
                crop: CropTransform(),
                adjustments: ImageAdjustmentOptions(antiMoireEnabled: false, captionText: "這是一段非常長的姓名與註解測試文字1234567890")
            )
        )
        XCTAssertEqual(longOut.captionStyle, .whiteTextBlackOutline)
        XCTAssertEqual(longOut.widthPx, config.widthPx)
        XCTAssertEqual(longOut.heightPx, config.heightPx)
    }

    // MARK: - Helpers

    private func levelVariance(_ levels: [UInt8]) -> Double {
        guard !levels.isEmpty else { return 0 }
        let count = Double(levels.count)
        let mean = levels.reduce(0.0) { $0 + Double($1) } / count
        return levels.reduce(0.0) { acc, level in
            let diff = Double(level) - mean
            return acc + diff * diff
        } / count
    }

    private func makeSolidCGImage(width: Int, height: Int, grayByte: UInt8) throws -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            bytes[i] = grayByte
            bytes[i + 1] = grayByte
            bytes[i + 2] = grayByte
            bytes[i + 3] = 255
        }
        return try makeRGBACGImage(bytes: bytes, width: width, height: height)
    }

    private func makeCheckerboardCGImage(width: Int, height: Int, cellSize: Int) throws -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        for y in 0..<height {
            for x in 0..<width {
                let isBlack = ((x / cellSize) + (y / cellSize)) % 2 == 0
                let v: UInt8 = isBlack ? 0 : 255
                let idx = (y * width + x) * 4
                bytes[idx] = v
                bytes[idx + 1] = v
                bytes[idx + 2] = v
                bytes[idx + 3] = 255
            }
        }
        return try makeRGBACGImage(bytes: bytes, width: width, height: height)
    }

    private func makeHorizontalScanlineCGImage(width: Int, height: Int, periodPx: Int) throws -> CGImage {
        var bytes = [UInt8](repeating: 255, count: width * height * 4)
        let twoPiOverPeriod = (2.0 * Double.pi) / Double(periodPx)
        for y in 0..<height {
            let s = sin(Double(y) * twoPiOverPeriod)
            let v = UInt8(min(max(128.0 + 115.0 * s, 0.0), 255.0).rounded())
            for x in 0..<width {
                let idx = (y * width + x) * 4
                bytes[idx] = v
                bytes[idx + 1] = v
                bytes[idx + 2] = v
                bytes[idx + 3] = 255
            }
        }
        return try makeRGBACGImage(bytes: bytes, width: width, height: height)
    }

    private func makeRGBACGImage(bytes: [UInt8], width: Int, height: Int) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let data = Data(bytes)
        let provider = try XCTUnwrap(CGDataProvider(data: data as CFData))
        return try XCTUnwrap(
            CGImage(
                width: width,
                height: height,
                bitsPerComponent: 8,
                bitsPerPixel: 32,
                bytesPerRow: width * 4,
                space: colorSpace,
                bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
                provider: provider,
                decode: nil,
                shouldInterpolate: false,
                intent: .defaultIntent
            )
        )
    }
}
