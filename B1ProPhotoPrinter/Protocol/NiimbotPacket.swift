import Foundation

/// Request command opcodes sent to NIIMBOT printers over BLE GATT.
public enum NiimbotRequestCommand: UInt8, Sendable {
    case connect = 0xC1
    case cancelPrint = 0xDA
    case heartbeat = 0xDC
    case pageEnd = 0xE3
    case pageStart = 0x03
    case printBitmapRow = 0x85
    case printEmptyRow = 0x84
    case printBitmapRowGray = 0x8D
    case printEnd = 0xF3
    case printerInfo = 0x40
    case printerStatusData = 0xA5
    case printStart = 0x01
    case printStatus = 0xA3
    case rfidInfo = 0x1A
    case setDensity = 0x21
    case setLabelType = 0x23
    case setPageSize = 0x13
}

/// Response command opcodes received from NIIMBOT printers over BLE NOTIFY.
public enum NiimbotResponseCommand: UInt8, Sendable {
    case notSupported = 0x00
    case connect = 0xC2
    case cancelPrint = 0xD0
    case heartbeatAdvanced1 = 0xDD
    case heartbeatBasic = 0xDE
    case heartbeatPrinterInfo = 0xDF
    case heartbeatAdvanced2 = 0xD9
    case pageStart = 0x04
    case printerCheckLine = 0xD3
    case printEnd = 0xF4
    case printerInfoPrinterCode = 0x48
    case printerStatusData = 0xB5
    case printStatus = 0xB3
    case printError = 0xDB
    case printStart = 0x02
    case rfidInfo = 0x1B
    case setDensity = 0x31
    case setLabelType = 0x33
    case setPageSize = 0x14
    case pageEnd = 0xE4
}

/// NIIMBOT error codes carried in `0xDB` (`In_PrintError`) or status error byte.
public enum NiimbotPrintErrorCode: UInt8, Error, Equatable, Sendable {
    case coverOpen = 0x01
    case lackPaper = 0x02
    case lowBattery = 0x03
    case batteryException = 0x04
    case userCancel = 0x05
    case dataError = 0x06
    case overheat = 0x07
    case paperOutException = 0x08
    case printerBusy = 0x09
    case noPrinterHead = 0x0A
    case temperatureLow = 0x0B
    case printerHeadLoose = 0x0C
    case wrongPaper = 0x10
    case setPaperFail = 0x11
    case setPrintModeFail = 0x12
    case setPrintDensityFail = 0x13
    case communicationException = 0x16
    case canvasParameterError = 0x18
    case receiveDataTimeout = 0x34

    public var localizedDescriptionZh: String {
        switch self {
        case .coverOpen: return "印表機上蓋未關緊，請蓋好上蓋後重試。"
        case .lackPaper, .paperOutException: return "偵測不到標籤紙或紙卷已用完，請檢查裝紙。"
        case .lowBattery, .batteryException: return "印表機電量過低，請充電後再試。"
        case .userCancel: return "列印已被取消。"
        case .dataError, .communicationException, .receiveDataTimeout: return "列印資料傳輸異常，請確認紙張與出紙狀況。"
        case .overheat: return "印字頭過熱，請稍候降溫再印。"
        case .printerBusy: return "印表機忙碌中，請稍候再試。"
        case .noPrinterHead, .printerHeadLoose: return "印字頭異常或未定位。"
        case .temperatureLow: return "環境或印字頭溫度過低。"
        case .wrongPaper, .setPaperFail: return "紙張設定與裝入紙卷不符。"
        case .setPrintModeFail: return "此機型不支援目前的列印模式設定。"
        case .setPrintDensityFail: return "列印濃度設定失敗。"
        case .canvasParameterError: return "標籤尺寸參數超過印表機支援範圍。"
        }
    }
}

/// Standard 8-bit length NIIMBOT packet (`0x55 0x55 cmd len data... xor 0xAA 0xAA`).
/// Note: Connect (`0xC1`) prepends `0x03` before the frame.
public struct NiimbotPacket: Equatable, Sendable {
    public static let head: [UInt8] = [0x55, 0x55]
    public static let tail: [UInt8] = [0xAA, 0xAA]

    public let command: UInt8
    public let data: [UInt8]
    public let expectedResponses: [UInt8]
    public let isOneWay: Bool

    public init(
        command: UInt8,
        data: [UInt8] = [],
        expectedResponses: [UInt8] = [],
        isOneWay: Bool = false
    ) {
        self.command = command
        self.data = data
        self.expectedResponses = expectedResponses
        self.isOneWay = isOneWay
    }

    public init(
        command: NiimbotRequestCommand,
        data: [UInt8] = [],
        expectedResponses: [NiimbotResponseCommand] = [],
        isOneWay: Bool = false
    ) {
        self.command = command.rawValue
        self.data = data
        self.expectedResponses = expectedResponses.map(\.rawValue)
        self.isOneWay = isOneWay
    }

    public var checksum: UInt8 {
        var xorValue = command ^ UInt8(data.count & 0xFF)
        for byte in data {
            xorValue ^= byte
        }
        return xorValue
    }

    public func toBytes() -> Data {
        precondition(data.count <= 0xFF, "8-bit NiimbotPacket payload exceeds 255 bytes")
        var bytes: [UInt8] = []
        bytes.reserveCapacity(data.count + 8)
        if command == NiimbotRequestCommand.connect.rawValue {
            bytes.append(0x03)
        }
        bytes.append(contentsOf: Self.head)
        bytes.append(command)
        bytes.append(UInt8(data.count))
        bytes.append(contentsOf: data)
        bytes.append(checksum)
        bytes.append(contentsOf: Self.tail)
        return Data(bytes)
    }
}

/// 16-bit length NIIMBOT packet (`0x55 0x55 cmd lenHi lenLo data... xor 0xAA 0xAA`).
/// Used by `PrintBitmapRowGray` (`0x8D`) whose payload can exceed 255 bytes.
public struct NiimbotPacket16: Equatable, Sendable {
    public let command: UInt8
    public let data: [UInt8]
    public let isOneWay: Bool

    public init(command: UInt8, data: [UInt8], isOneWay: Bool = true) {
        self.command = command
        self.data = data
        self.isOneWay = isOneWay
    }

    public init(command: NiimbotRequestCommand, data: [UInt8], isOneWay: Bool = true) {
        self.command = command.rawValue
        self.data = data
        self.isOneWay = isOneWay
    }

    public var checksum: UInt8 {
        let lenHi = UInt8((data.count >> 8) & 0xFF)
        let lenLo = UInt8(data.count & 0xFF)
        var xorValue = command ^ lenHi ^ lenLo
        for byte in data {
            xorValue ^= byte
        }
        return xorValue
    }

    public func toBytes() -> Data {
        precondition(data.count <= 0xFFFF, "16-bit NiimbotPacket16 payload exceeds 65535 bytes")
        let lenHi = UInt8((data.count >> 8) & 0xFF)
        let lenLo = UInt8(data.count & 0xFF)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(data.count + 8)
        bytes.append(contentsOf: NiimbotPacket.head)
        bytes.append(command)
        bytes.append(lenHi)
        bytes.append(lenLo)
        bytes.append(contentsOf: data)
        bytes.append(checksum)
        bytes.append(contentsOf: NiimbotPacket.tail)
        return Data(bytes)
    }
}

/// Type-erased wire packet wrapper for streaming both 8-bit and 16-bit frames uniformly.
public enum WirePacket: Equatable, Sendable {
    case standard(NiimbotPacket)
    case extended16(NiimbotPacket16)

    public var command: UInt8 {
        switch self {
        case .standard(let p): return p.command
        case .extended16(let p): return p.command
        }
    }

    public var isOneWay: Bool {
        switch self {
        case .standard(let p): return p.isOneWay
        case .extended16(let p): return p.isOneWay
        }
    }

    public var expectedResponses: [UInt8] {
        switch self {
        case .standard(let p): return p.expectedResponses
        case .extended16: return []
        }
    }

    public func toBytes() -> Data {
        switch self {
        case .standard(let p): return p.toBytes()
        case .extended16(let p): return p.toBytes()
        }
    }
}
