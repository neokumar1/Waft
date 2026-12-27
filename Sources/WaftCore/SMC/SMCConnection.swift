import CSMC
import Foundation
import IOKit

public enum SMCError: Error, Equatable {
    case unavailable
    case notFound
    case notPermitted
    /// The firmware refused the request, for example while macOS holds the fans.
    case rejected(UInt8)
    case failed(Int32)
}

/// Reads and writes SMC keys. A protocol so the fan rules can be tested without hardware.
public protocol SMCPort: AnyObject {
    func read(_ key: FourCC) throws -> SMCValue
    func write(_ key: FourCC, _ value: SMCValue) throws
}

extension SMCPort {
    public func number(_ key: FourCC) -> Double? {
        (try? read(key))?.number
    }

    /// Writes a number using whatever type the key already has.
    public func write(_ key: FourCC, number: Double) throws {
        guard let value = try read(key).replacing(with: number) else { throw SMCError.rejected(0) }
        try write(key, value)
    }
}

/// A connection to the AppleSMC driver. Reading works for any user; writing needs root.
/// Not thread safe: keep each connection on one queue or actor.
public final class SMCConnection: SMCPort {
    private enum Command: UInt8 {
        case readBytes = 5, writeBytes = 6, keyAtIndex = 8, keyInfo = 9
    }

    private let connection: io_connect_t
    private var infoCache: [FourCC: CSMCKeyInfo] = [:]

    public init() throws {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("AppleSMC"))
        guard service != 0 else { throw SMCError.unavailable }
        defer { IOObjectRelease(service) }
        var connection: io_connect_t = 0
        guard IOServiceOpen(service, mach_task_self_, 0, &connection) == kIOReturnSuccess else {
            throw SMCError.unavailable
        }
        self.connection = connection
    }

    deinit { IOServiceClose(connection) }

    public func read(_ key: FourCC) throws -> SMCValue {
        let info = try info(for: key)
        var input = CSMCParam()
        input.key = key.raw
        input.keyInfo.dataSize = info.dataSize
        let output = try call(.readBytes, input)
        let bytes = withUnsafeBytes(of: output.bytes) { Array($0.prefix(Int(info.dataSize))) }
        return SMCValue(type: FourCC(raw: info.dataType), bytes: bytes)
    }

    public func write(_ key: FourCC, _ value: SMCValue) throws {
        let info = try info(for: key)
        guard value.type.raw == info.dataType, value.bytes.count == Int(info.dataSize), value.bytes.count <= 32 else {
            throw SMCError.rejected(0)
        }
        var input = CSMCParam()
        input.key = key.raw
        input.keyInfo.dataSize = info.dataSize
        withUnsafeMutableBytes(of: &input.bytes) { $0.copyBytes(from: value.bytes) }
        _ = try call(.writeBytes, input)
    }

    /// Every key on this Mac whose name starts with one of the given characters.
    public func keys(startingWith prefixes: Set<Character>) -> [FourCC] {
        // The key count is the one value the SMC reports in big endian order.
        guard let count = try? read("#KEY").bytes.reduce(0, { $0 << 8 | Int($1) }) else { return [] }
        return (0..<min(count, 10_000)).compactMap { index in
            var input = CSMCParam()
            input.index = UInt32(index)
            guard let output = try? call(.keyAtIndex, input) else { return nil }
            let key = FourCC(raw: output.key)
            guard let first = key.description.first, prefixes.contains(first) else { return nil }
            return key
        }
    }

    private func info(for key: FourCC) throws -> CSMCKeyInfo {
        if let cached = infoCache[key] { return cached }
        var input = CSMCParam()
        input.key = key.raw
        let info = try call(.keyInfo, input).keyInfo
        infoCache[key] = info
        return info
    }

    private func call(_ command: Command, _ parameters: CSMCParam) throws -> CSMCParam {
        var input = parameters
        input.command = command.rawValue
        var output = CSMCParam()
        var size = MemoryLayout<CSMCParam>.stride
        let result = IOConnectCallStructMethod(connection, 2, &input, size, &output, &size)
        switch result {
        case kIOReturnSuccess: break
        case kIOReturnNotPrivileged, kIOReturnNotPermitted: throw SMCError.notPermitted
        default: throw SMCError.failed(result)
        }
        switch output.result {
        case 0: return output
        case 0x84: throw SMCError.notFound
        default: throw SMCError.rejected(output.result)
        }
    }
}
