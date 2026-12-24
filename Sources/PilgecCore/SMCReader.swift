import Foundation
import IOKit

/// Doğrudan AppleSMC çekirdek sürücüsünden (~5 µs, alt süreçsiz) anlık güç sensörlerini (`PSTR`, `PDTR`, `VD0R`, `ID0R`) okur.
public final class SMCReader {
    public enum Key: String {
        /// Anlık toplam sistem güç tüketimi (Watt)
        case systemTotalWatts = "PSTR"
        /// Adaptörden giren anlık toplam DC gücü (Watt)
        case adapterInputWatts = "PDTR"
        /// Adaptör giriş voltajı (Volt)
        case adapterVoltage = "VD0R"
        /// Adaptör giriş akımı (Amper)
        case adapterCurrent = "ID0R"
    }

    public struct SMCVersion {
        public var major: UInt8 = 0
        public var minor: UInt8 = 0
        public var build: UInt8 = 0
        public var reserved: UInt8 = 0
        public var release: UInt16 = 0
    }

    public struct SMCPLimitData {
        public var version: UInt16 = 0
        public var length: UInt16 = 0
        public var cpuPLimit: UInt32 = 0
        public var gpuPLimit: UInt32 = 0
        public var memPLimit: UInt32 = 0
    }

    public struct SMCKeyInfo {
        public var dataSize: UInt32 = 0
        public var dataType: UInt32 = 0
        public var dataAttributes: UInt8 = 0
        public var pad0: UInt8 = 0
        public var pad1: UInt8 = 0
        public var pad2: UInt8 = 0
    }

    public typealias SMCBytes = (
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8,
        UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8, UInt8
    )

    public struct SMCKeyData {
        public var key: UInt32 = 0
        public var vers = SMCVersion()
        public var padAfterVers: UInt16 = 0
        public var pLimitData = SMCPLimitData()
        public var keyInfo = SMCKeyInfo()
        public var result: UInt8 = 0
        public var status: UInt8 = 0
        public var data8: UInt8 = 0
        public var padBeforeData32: UInt8 = 0
        public var data32: UInt32 = 0
        public var bytes: SMCBytes = (
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0,
            0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0
        )
    }

    public static var structSize: Int { MemoryLayout<SMCKeyData>.size }
    public static var bytesOffset: Int { MemoryLayout<SMCKeyData>.offset(of: \.bytes) ?? -1 }

    private static let kernelIndexSMC: UInt32 = 2
    private static let cmdReadBytes: UInt8 = 5
    private static let cmdReadKeyInfo: UInt8 = 9

    private enum CachedKeyInfo {
        case valid(dataSize: UInt32, dataType: UInt32)
        case unsupported
    }

    private var connection: io_connect_t = IO_OBJECT_NULL
    private var connectionAttempted = false
    private var keyInfoCache: [UInt32: CachedKeyInfo] = [:]

    public init() {}

    deinit {
        close()
    }

    public static func fourCharCode(_ text: String) -> UInt32 {
        var code: UInt32 = 0
        for byte in text.utf8.prefix(4) {
            code = (code << 8) | UInt32(byte)
        }
        return code
    }

    private func openIfNeeded() -> Bool {
        if connection != IO_OBJECT_NULL {
            return true
        }
        if connectionAttempted {
            return false
        }
        connectionAttempted = true
        guard Self.structSize == 80, Self.bytesOffset == 48 else {
            return false
        }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != IO_OBJECT_NULL else {
            return false
        }
        defer { IOObjectRelease(service) }

        var conn: io_connect_t = IO_OBJECT_NULL
        let kr = IOServiceOpen(service, mach_task_self_, 0, &conn)
        guard kr == KERN_SUCCESS, conn != IO_OBJECT_NULL else {
            return false
        }
        connection = conn
        return true
    }

    public func close() {
        if connection != IO_OBJECT_NULL {
            IOServiceClose(connection)
            connection = IO_OBJECT_NULL
        }
    }

    private func callSMC(_ input: inout SMCKeyData, _ output: inout SMCKeyData) -> Bool {
        var outSize = MemoryLayout<SMCKeyData>.stride
        let kr = IOConnectCallStructMethod(
            connection,
            Self.kernelIndexSMC,
            &input,
            MemoryLayout<SMCKeyData>.stride,
            &output,
            &outSize
        )
        return kr == KERN_SUCCESS && output.result == 0
    }

    public func readDouble(_ key: Key) -> Double? {
        guard openIfNeeded() else { return nil }
        let keyCode = Self.fourCharCode(key.rawValue)

        let dataSize: UInt32
        let dataType: UInt32

        if let cached = keyInfoCache[keyCode] {
            switch cached {
            case .valid(let size, let type):
                dataSize = size
                dataType = type
            case .unsupported:
                return nil
            }
        } else {
            var infoIn = SMCKeyData()
            infoIn.key = keyCode
            infoIn.data8 = Self.cmdReadKeyInfo
            var infoOut = SMCKeyData()
            guard callSMC(&infoIn, &infoOut),
                  infoOut.keyInfo.dataSize > 0,
                  infoOut.keyInfo.dataSize <= 32 else {
                keyInfoCache[keyCode] = .unsupported
                return nil
            }
            dataSize = infoOut.keyInfo.dataSize
            dataType = infoOut.keyInfo.dataType
            keyInfoCache[keyCode] = .valid(dataSize: dataSize, dataType: dataType)
        }

        var readIn = SMCKeyData()
        readIn.key = keyCode
        readIn.keyInfo.dataSize = dataSize
        readIn.data8 = Self.cmdReadBytes
        var readOut = SMCKeyData()
        guard callSMC(&readIn, &readOut) else {
            return nil
        }

        return withUnsafeBytes(of: readOut.bytes) { rawBuf in
            let slice = Array(rawBuf.prefix(Int(dataSize)))
            return Self.decodeValue(dataType: dataType, dataSize: dataSize, bytes: slice)
        }
    }

    public static func decodeValue(dataType: UInt32, dataSize: UInt32, bytes: [UInt8]) -> Double? {
        guard bytes.count >= Int(dataSize), dataSize > 0 else { return nil }

        // "flt " — AppleSMC IEEE-754 32-bit little-endian kayan nokta
        if dataType == fourCharCode("flt "), dataSize == 4 {
            let bits = UInt32(bytes[0])
                | (UInt32(bytes[1]) << 8)
                | (UInt32(bytes[2]) << 16)
                | (UInt32(bytes[3]) << 24)
            let val = Double(Float(bitPattern: bits))
            return val.isFinite ? val : nil
        }

        // "spXY" — İşaretli 16-bit big-endian sabit nokta (örn. sp78 -> 8 kesir biti)
        if (dataType >> 16) == 0x7370, dataSize == 2, let frac = hexNibble(UInt8(dataType & 0xFF)) {
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw) / Double(1 << frac)
        }

        // "fpXY" — İşaretsiz 16-bit big-endian sabit nokta (örn. fpe2 -> 2 kesir biti)
        if (dataType >> 16) == 0x6670, dataSize == 2, let frac = hexNibble(UInt8(dataType & 0xFF)) {
            let raw = (UInt16(bytes[0]) << 8) | UInt16(bytes[1])
            return Double(raw) / Double(1 << frac)
        }

        if dataType == fourCharCode("ui8 "), dataSize == 1 {
            return Double(bytes[0])
        }
        if dataType == fourCharCode("ui16"), dataSize == 2 {
            return Double((UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
        }
        if dataType == fourCharCode("ui32"), dataSize == 4 {
            let raw = (UInt32(bytes[0]) << 24)
                | (UInt32(bytes[1]) << 16)
                | (UInt32(bytes[2]) << 8)
                | UInt32(bytes[3])
            return Double(raw)
        }
        if dataType == fourCharCode("si16"), dataSize == 2 {
            let raw = Int16(bitPattern: (UInt16(bytes[0]) << 8) | UInt16(bytes[1]))
            return Double(raw)
        }

        return nil
    }

    private static func hexNibble(_ ascii: UInt8) -> Int? {
        if ascii >= 0x30 && ascii <= 0x39 { return Int(ascii - 0x30) }
        if ascii >= 0x61 && ascii <= 0x66 { return Int(ascii - 0x61 + 10) }
        if ascii >= 0x41 && ascii <= 0x46 { return Int(ascii - 0x41 + 10) }
        return nil
    }
}
