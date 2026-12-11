import Foundation

/// Parsed response frame received from printer NOTIFY characteristic.
public struct NiimbotIncomingPacket: Equatable, Sendable {
    public let command: UInt8
    public let data: [UInt8]

    public init(command: UInt8, data: [UInt8]) {
        self.command = command
        self.data = data
    }
}

/// Decoded B1 Pro heartbeat (`0xDC [04]` -> `0xD9`, 13-byte payload).
public struct B1ProHeartbeat: Equatable, Sendable {
    public let chargePercent: Int
    public let thermalRaw: UInt8
    public let lidClosed: Bool
    public let paperInserted: Bool
    public let paperRfidOk: Bool
    public let rawBytes: [UInt8]

    public var isReadyToPrint: Bool {
        lidClosed && paperInserted
    }
}

/// Decoded `0xB3` (`In_PrintStatus`) progress payload.
public struct NiimbotPrintStatus: Equatable, Sendable {
    public let page: UInt16
    public let printPercent: Int
    public let feedPercent: Int
    public let errorCode: UInt8?
}

/// Decoded `0x1B` (`In_RfidInfo`) consumable tag payload.
public struct NiimbotRfidInfo: Equatable, Sendable {
    public let barcode: String
    public let serialNumber: String
    public let printLimit: Int
    public let usedPaper: Int
    public let consumablesType: UInt8
    public let capacity: Int?

    public init(
        barcode: String,
        serialNumber: String,
        printLimit: Int,
        usedPaper: Int,
        consumablesType: UInt8,
        capacity: Int?
    ) {
        self.barcode = barcode
        self.serialNumber = serialNumber
        self.printLimit = printLimit
        self.usedPaper = usedPaper
        self.consumablesType = consumablesType
        self.capacity = capacity
    }
}

/// Packet builders and bitmap/grayscale row encoders for NIIMBOT Protocol V4 (B1 Pro).
public enum NiimbotProtocolCodec {
    public static func connectPacket() -> NiimbotPacket {
        NiimbotPacket(command: .connect, data: [0x01], expectedResponses: [.connect])
    }

    public static func printerStatusDataPacket() -> NiimbotPacket {
        NiimbotPacket(command: .printerStatusData, data: [0x01], expectedResponses: [.printerStatusData])
    }

    public static func printerModelIdPacket() -> NiimbotPacket {
        NiimbotPacket(command: .printerInfo, data: [0x08], expectedResponses: [.printerInfoPrinterCode])
    }

    public static func heartbeatPacket(type: UInt8 = 0x04, oneWay: Bool = false) -> NiimbotPacket {
        NiimbotPacket(
            command: NiimbotRequestCommand.heartbeat.rawValue,
            data: [type],
            expectedResponses: oneWay ? [] : [
                NiimbotResponseCommand.heartbeatAdvanced2.rawValue,
                NiimbotResponseCommand.heartbeatAdvanced1.rawValue,
                NiimbotResponseCommand.heartbeatBasic.rawValue,
                NiimbotResponseCommand.heartbeatPrinterInfo.rawValue,
            ],
            isOneWay: oneWay
        )
    }

    public static func rfidInfoPacket() -> NiimbotPacket {
        NiimbotPacket(command: .rfidInfo, data: [0x01], expectedResponses: [.rfidInfo])
    }

    public static func setDensityPacket(_ density: Int) -> NiimbotPacket {
        let clamped = UInt8(min(max(density, 1), 5))
        return NiimbotPacket(command: .setDensity, data: [clamped], expectedResponses: [.setDensity])
    }

    public static func setLabelTypePacket(_ labelType: NiimbotLabelType) -> NiimbotPacket {
        NiimbotPacket(command: .setLabelType, data: [labelType.rawValue], expectedResponses: [.setLabelType])
    }

    /// 9-byte `PrintStart` (`0x01`) for B1 Pro `v4` print task.
    /// `pageColor`: `0` = SingleColor, `3` = Grayscale (16-level).
    /// `speed`: `0` = quality/slow, `1` = speed/fast.
    public static func printStartV4Packet(totalPages: UInt16 = 1, pageColor: UInt8 = 0, speed: UInt8 = 1) -> NiimbotPacket {
        let pagesHi = UInt8((totalPages >> 8) & 0xFF)
        let pagesLo = UInt8(totalPages & 0xFF)
        return NiimbotPacket(
            command: .printStart,
            data: [pagesHi, pagesLo, 0x00, 0x00, 0x00, 0x00, pageColor, speed, 0x00],
            expectedResponses: [.printStart]
        )
    }

    public static func printStatusPacket(oneWay: Bool = false) -> NiimbotPacket {
        NiimbotPacket(
            command: .printStatus,
            data: [0x01],
            expectedResponses: oneWay ? [] : [.printStatus],
            isOneWay: oneWay
        )
    }

    /// 13-byte `SetPageSize` (`0x13`) for B1 Pro `v4` print task.
    public static func setPageSizeV4Packet(rows: UInt16, cols: UInt16, copies: UInt16 = 1) -> NiimbotPacket {
        NiimbotPacket(
            command: .setPageSize,
            data: [
                UInt8((rows >> 8) & 0xFF), UInt8(rows & 0xFF),
                UInt8((cols >> 8) & 0xFF), UInt8(cols & 0xFF),
                UInt8((copies >> 8) & 0xFF), UInt8(copies & 0xFF),
                0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00
            ],
            expectedResponses: [.setPageSize]
        )
    }

    public static func pageEndPacket() -> NiimbotPacket {
        NiimbotPacket(command: .pageEnd, data: [0x01], expectedResponses: [.pageEnd])
    }

    public static func printEndPacket() -> NiimbotPacket {
        NiimbotPacket(command: .printEnd, data: [0x01], expectedResponses: [.printEnd])
    }

    // MARK: - 1-bit Monochrome Row Encoding (`0x84` / `0x85` total mode)

    /// Encodes an MSB-first packed 1-bit bitmap (`1` = black, `0` = white, `stride = (width + 7) / 8`)
    /// into NIIMBOT `0x84` (empty) and `0x85` (total-mode bitmap) row packets.
    public static func encodeMonoRows(packedBits: [UInt8], width: Int, height: Int) -> [WirePacket] {
        let stride = (width + 7) / 8
        precondition(packedBits.count == stride * height, "packedBits size mismatch")
        var packets: [WirePacket] = []
        var row = 0

        while row < height {
            let baseOffset = row * stride
            let isVoid = (0..<stride).allSatisfy { packedBits[baseOffset + $0] == 0 }

            var run = 1
            while row + run < height && run < 200 {
                let nextOffset = (row + run) * stride
                var same = true
                for b in 0..<stride where packedBits[baseOffset + b] != packedBits[nextOffset + b] {
                    same = false
                    break
                }
                if !same { break }
                run += 1
            }

            let rowHi = UInt8((row >> 8) & 0xFF)
            let rowLo = UInt8(row & 0xFF)
            let runByte = UInt8(run)

            if isVoid {
                let pkt = NiimbotPacket(
                    command: .printEmptyRow,
                    data: [rowHi, rowLo, runByte],
                    isOneWay: true
                )
                packets.append(.standard(pkt))
            } else {
                var blackCount = 0
                for b in 0..<stride {
                    blackCount += packedBits[baseOffset + b].nonzeroBitCount
                }
                let totalLo = UInt8(blackCount & 0xFF)
                let totalHi = UInt8((blackCount >> 8) & 0xFF)

                var payload: [UInt8] = []
                payload.reserveCapacity(6 + stride)
                payload.append(rowHi)
                payload.append(rowLo)
                payload.append(0x00)
                payload.append(totalLo)
                payload.append(totalHi)
                payload.append(runByte)
                payload.append(contentsOf: packedBits[baseOffset..<(baseOffset + stride)])

                let pkt = NiimbotPacket(
                    command: .printBitmapRow,
                    data: payload,
                    isOneWay: true
                )
                packets.append(.standard(pkt))
            }

            row += run
        }

        return packets
    }

    // MARK: - 16-level Grayscale Row Encoding (`0x8D` PrintBitmapRowGray)

    /// Compresses packed 4-bit grayscale bytes (two pixels per byte, high nibble first, `0`=white..`15`=black)
    /// matching `niimbluelib` `PacketGenerator.compressGrayRow`.
    public static func compressGrayRow(_ packedRow: [UInt8]) -> (runs: [UInt8], data: [UInt8]) {
        var levels = [UInt8](repeating: 0, count: packedRow.count * 2)
        for i in 0..<packedRow.count {
            levels[i * 2] = (packedRow[i] >> 4) & 0x0F
            levels[i * 2 + 1] = packedRow[i] & 0x0F
        }

        var runs: [UInt8] = []
        var packed: [UInt8] = []
        packed.reserveCapacity(packedRow.count)

        var x = 0
        while x < levels.count {
            let a = levels[x]
            let b = levels[x + 1]
            packed.append((a << 4) | b)
            x += 2

            if a != b || runs.count > 250 {
                continue
            }

            var count = 0
            while x + count < levels.count && count < 252 && levels[x + count] == b {
                count += 1
            }

            // Runs cover whole data bytes (even dot count).
            count &= ~1
            if count < 6 {
                continue
            }

            let at = packed.count - 1
            runs.append(UInt8(((count + 2) & 0xFE) | ((at >> 8) & 1)))
            runs.append(UInt8(at & 0xFF))
            x += count
        }

        return (runs, packed)
    }

    public static func printGrayEmptyRowsPacket(row: Int, repeats: Int) -> NiimbotPacket16 {
        precondition((1...255).contains(repeats), "Gray empty row repeats must be in 1...255")
        let rowHi = UInt8((row >> 8) & 0xFF)
        let rowLo = UInt8(row & 0xFF)
        return NiimbotPacket16(
            command: .printBitmapRowGray,
            data: [0x84, rowHi, rowLo, UInt8(repeats), 0x00],
            isOneWay: true
        )
    }

    public static func printGrayDataRowPacket(row: Int, repeats: Int, packedRow: [UInt8]) -> NiimbotPacket16 {
        precondition((1...255).contains(repeats), "Gray row repeats must be in 1...255")
        let compressed = compressGrayRow(packedRow)
        let rowHi = UInt8((row >> 8) & 0xFF)
        let rowLo = UInt8(row & 0xFF)
        var payload: [UInt8] = []
        payload.reserveCapacity(5 + compressed.runs.count + compressed.data.count)
        payload.append(0x86)
        payload.append(rowHi)
        payload.append(rowLo)
        payload.append(UInt8(repeats))
        payload.append(UInt8(compressed.runs.count))
        payload.append(contentsOf: compressed.runs)
        payload.append(contentsOf: compressed.data)
        return NiimbotPacket16(command: .printBitmapRowGray, data: payload, isOneWay: true)
    }

    /// Encodes 4-bit grayscale pixel levels (`0` = white, `15` = black, `width` must be even)
    /// into 16-bit length `0x8D` (`PrintBitmapRowGray`) packets.
    public static func encodeGray16Rows(levels: [UInt8], width: Int, height: Int) -> [WirePacket] {
        precondition(width % 2 == 0, "Grayscale width must be even")
        precondition(levels.count == width * height, "levels size mismatch")
        let packedStride = width / 2
        var packedAll = [UInt8](repeating: 0, count: packedStride * height)

        for y in 0..<height {
            let srcRow = y * width
            let dstRow = y * packedStride
            for pair in 0..<packedStride {
                let l1 = min(levels[srcRow + pair * 2], 15)
                let l2 = min(levels[srcRow + pair * 2 + 1], 15)
                packedAll[dstRow + pair] = (l1 << 4) | l2
            }
        }

        var packets: [WirePacket] = []
        var row = 0

        while row < height {
            let baseOffset = row * packedStride
            let isVoid = (0..<packedStride).allSatisfy { packedAll[baseOffset + $0] == 0 }

            var totalRepeats = 1
            while row + totalRepeats < height {
                let nextOffset = (row + totalRepeats) * packedStride
                var same = true
                for b in 0..<packedStride where packedAll[baseOffset + b] != packedAll[nextOffset + b] {
                    same = false
                    break
                }
                if !same { break }
                totalRepeats += 1
            }

            var currentRow = row
            var remaining = totalRepeats
            let rowSlice = Array(packedAll[baseOffset..<(baseOffset + packedStride)])

            while remaining > 0 {
                let chunkRepeats = min(255, remaining)
                if isVoid {
                    packets.append(.extended16(printGrayEmptyRowsPacket(row: currentRow, repeats: chunkRepeats)))
                } else {
                    packets.append(.extended16(printGrayDataRowPacket(row: currentRow, repeats: chunkRepeats, packedRow: rowSlice)))
                }
                currentRow += chunkRepeats
                remaining -= chunkRepeats
            }

            row += totalRepeats
        }

        return packets
    }

    // MARK: - BLE MTU Chunking

    /// Splits a serialized wire frame into BLE write chunks `<= max(20, maxChunkLength)` bytes.
    public static func chunkForBLE(_ data: Data, maxChunkLength: Int) -> [Data] {
        let limit = max(20, maxChunkLength)
        if data.count <= limit {
            return [data]
        }
        var chunks: [Data] = []
        chunks.reserveCapacity((data.count + limit - 1) / limit)
        var offset = 0
        while offset < data.count {
            let end = min(offset + limit, data.count)
            chunks.append(data.subdata(in: offset..<end))
            offset = end
        }
        return chunks
    }

    /// Concatenates serialized row frames into a continuous byte stream sliced into full BLE MTU chunks.
    /// Eliminates half-empty per-row tail writes so dense 16-grayscale photos stream ahead of printhead feed speed.
    public static func packRowStreamForBLE(_ packets: [WirePacket], maxChunkLength: Int) -> [Data] {
        let limit = max(20, maxChunkLength)
        var totalBytes = 0
        let serialized: [Data] = packets.map { pkt in
            let bytes = pkt.toBytes()
            totalBytes += bytes.count
            return bytes
        }
        guard totalBytes > 0 else { return [] }

        var stream = Data()
        stream.reserveCapacity(totalBytes)
        for frame in serialized {
            stream.append(frame)
        }
        return chunkForBLE(stream, maxChunkLength: limit)
    }

    // MARK: - Response Decoders

    /// Decodes protocol version from `0xB5` (`In_PrinterStatusData`) response bytes.
    public static func decodeProtocolVersion(fromB5Data data: [UInt8]) -> Int? {
        guard data.count >= 13 else { return nil }
        let n = Int(data[11]) * 100 + Int(data[12])
        if n >= 204 && n < 300 { return 3 }
        if n >= 302 { return 5 }
        if n >= 300 { return 4 }
        return 0
    }

    /// Decodes printer model ID from `0x48` (`In_PrinterInfoPrinterCode`) response bytes.
    public static func decodeModelId(from48Data data: [UInt8]) -> UInt16? {
        guard !data.isEmpty else { return nil }
        if data.count >= 2 {
            return (UInt16(data[0]) << 8) | UInt16(data[1])
        }
        return UInt16(data[0]) << 8
    }

    /// Decodes supported 300 dpi Pro (`4097` B1 Pro / `785` B21 Pro) heartbeat (`0xD9` Advanced2 or `0xDD` Advanced1).
    public static func decodeB1ProHeartbeat(
        command: UInt8,
        data: [UInt8],
        modelId: UInt16
    ) -> B1ProHeartbeat? {
        guard SupportedProModel.from(modelId: modelId) != nil else {
            return nil
        }

        if command == NiimbotResponseCommand.heartbeatAdvanced2.rawValue, data.count >= 9 {
            let rawCharge = Int(data[2])
            let chargePct = rawCharge <= 4 ? rawCharge * 25 : min(rawCharge, 100)
            return B1ProHeartbeat(
                chargePercent: min(max(chargePct, 0), 100),
                thermalRaw: data[3],
                lidClosed: data[4] == 0,
                paperInserted: data[5] == 0,
                paperRfidOk: data[6] != 0,
                rawBytes: data
            )
        }

        if command == NiimbotResponseCommand.heartbeatAdvanced1.rawValue {
            if data.count == 13 {
                let rawCharge = Int(data[10])
                let chargePct = rawCharge <= 4 ? rawCharge * 25 : min(rawCharge, 100)
                return B1ProHeartbeat(
                    chargePercent: chargePct,
                    thermalRaw: 0,
                    lidClosed: data[9] == 0,
                    paperInserted: data[11] == 0,
                    paperRfidOk: data[12] != 0,
                    rawBytes: data
                )
            } else if data.count == 19 {
                let rawCharge = Int(data[16])
                let chargePct = rawCharge <= 4 ? rawCharge * 25 : min(rawCharge, 100)
                return B1ProHeartbeat(
                    chargePercent: chargePct,
                    thermalRaw: 0,
                    lidClosed: data[15] == 0,
                    paperInserted: data[17] == 0,
                    paperRfidOk: data[18] != 0,
                    rawBytes: data
                )
            }
        }

        return nil
    }

    public static func decodePrintStatus(fromB3Data data: [UInt8]) -> NiimbotPrintStatus? {
        guard data.count >= 4 else { return nil }
        let page = (UInt16(data[0]) << 8) | UInt16(data[1])
        let printPct = Int(data[2])
        let feedPct = Int(data[3])
        let err: UInt8? = (data.count >= 10 && data[9] != 0) ? data[9] : nil
        return NiimbotPrintStatus(page: page, printPercent: printPct, feedPercent: feedPct, errorCode: err)
    }

    public static func decodeRowCounter(fromD3Data data: [UInt8]) -> UInt16? {
        guard data.count >= 2 else { return nil }
        return (UInt16(data[0]) << 8) | UInt16(data[1])
    }

    /// Decodes `0x1B` (`In_RfidInfo`) payload per `protocol-v4.md` spec.
    /// Returns `nil` when absent (1-byte response) or when payload framing is invalid.
    public static func decodeRfidInfo(from1BData data: [UInt8]) -> NiimbotRfidInfo? {
        // 1-byte payload indicates no RFID tag present; 8 bytes minimum for UUID.
        guard data.count > 8 else { return nil }
        var idx = 8 // skip uuid[8]

        guard idx < data.count else { return nil }
        let barcodeLen = Int(data[idx])
        idx += 1
        guard idx + barcodeLen <= data.count,
              let barcode = String(bytes: data[idx..<(idx + barcodeLen)], encoding: .utf8) else {
            return nil
        }
        idx += barcodeLen

        guard idx < data.count else { return nil }
        let serialLen = Int(data[idx])
        idx += 1
        guard idx + serialLen <= data.count,
              let serialNumber = String(bytes: data[idx..<(idx + serialLen)], encoding: .utf8) else {
            return nil
        }
        idx += serialLen

        // printLimit (u16 BE) + usedPaper (u16 BE) + consumablesType (u8)
        guard idx + 5 <= data.count else { return nil }
        let printLimit = Int((UInt16(data[idx]) << 8) | UInt16(data[idx + 1]))
        let usedPaper = Int((UInt16(data[idx + 2]) << 8) | UInt16(data[idx + 3]))
        let consumablesType = data[idx + 4]
        idx += 5

        let capacity: Int?
        if idx == data.count {
            capacity = nil
        } else if idx + 2 == data.count {
            capacity = Int((UInt16(data[idx]) << 8) | UInt16(data[idx + 1]))
        } else {
            return nil
        }

        return NiimbotRfidInfo(
            barcode: barcode,
            serialNumber: serialNumber,
            printLimit: printLimit,
            usedPaper: usedPaper,
            consumablesType: consumablesType,
            capacity: capacity
        )
    }
}

/// Incremental stream parser for NIIMBOT incoming NOTIFY frames.
/// Handles split BLE notifications, coalesced frames, and corrupted leading bytes.
public final class NiimbotResponseParser {
    private var buffer = [UInt8]()

    public init() {}

    public func reset() {
        buffer.removeAll(keepingCapacity: false)
    }

    public func append(_ data: Data) -> [NiimbotIncomingPacket] {
        guard !data.isEmpty else { return [] }
        buffer.append(contentsOf: data)
        var parsed: [NiimbotIncomingPacket] = []

        while true {
            guard let headIndex = findHeadIndex() else {
                if let last = buffer.last, last == 0x55 {
                    buffer = [0x55]
                } else {
                    buffer.removeAll(keepingCapacity: true)
                }
                break
            }

            if headIndex > 0 {
                buffer.removeFirst(headIndex)
            }

            // Minimum 8-bit frame: 55 55 cmd len crc AA AA (7 bytes)
            guard buffer.count >= 7 else { break }

            let cmd = buffer[2]
            let len = Int(buffer[3])
            let totalLen = 7 + len

            guard buffer.count >= totalLen else { break }

            let tail0 = buffer[totalLen - 2]
            let tail1 = buffer[totalLen - 1]
            let rxChecksum = buffer[totalLen - 3]
            let payload = Array(buffer[4..<(4 + len)])

            var calcChecksum = cmd ^ UInt8(len & 0xFF)
            for b in payload { calcChecksum ^= b }

            if tail0 == 0xAA && tail1 == 0xAA && rxChecksum == calcChecksum {
                parsed.append(NiimbotIncomingPacket(command: cmd, data: payload))
                buffer.removeFirst(totalLen)
            } else {
                // Resynchronize after false 0x55 0x55 sync
                buffer.removeFirst(2)
            }
        }

        return parsed
    }

    private func findHeadIndex() -> Int? {
        guard buffer.count >= 2 else { return nil }
        for i in 0..<(buffer.count - 1) {
            if buffer[i] == 0x55 && buffer[i + 1] == 0x55 {
                return i
            }
        }
        return nil
    }
}
