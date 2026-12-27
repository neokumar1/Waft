import Foundation

/// A four character code, used by the SMC for both key names and data types.
public struct FourCC: Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {
    public let raw: UInt32

    public init(raw: UInt32) { self.raw = raw }

    public init?(_ text: String) {
        let bytes = Array(text.utf8)
        guard bytes.count == 4 else { return nil }
        raw = bytes.reduce(0) { $0 << 8 | UInt32($1) }
    }

    public init(stringLiteral value: String) {
        guard let code = FourCC(value) else { preconditionFailure("\(value) is not four characters") }
        self = code
    }

    public var description: String {
        let bytes = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: raw >> $0) }
        return String(decoding: bytes, as: UTF8.self)
    }
}

/// A typed value as the SMC stores it.
public struct SMCValue: Equatable, Sendable {
    public let type: FourCC
    public let bytes: [UInt8]

    public init(type: FourCC, bytes: [UInt8]) {
        self.type = type
        self.bytes = bytes
    }

    /// The value as a number, or nil for types Waft has no use for.
    public var number: Double? {
        switch type {
        case "flt " where bytes.count >= 4:
            let value = Float(bitPattern: UInt32(truncatingIfNeeded: littleEndian(4)))
            return value.isFinite ? Double(value) : nil
        case "ui8 " where bytes.count >= 1, "flag" where bytes.count >= 1:
            return Double(bytes[0])
        case "ui16" where bytes.count >= 2:
            return Double(littleEndian(2))
        case "ui32" where bytes.count >= 4:
            return Double(littleEndian(4))
        case "ioft" where bytes.count >= 8:
            return Double(littleEndian(8)) / 65536
        default:
            return nil
        }
    }

    /// Encodes a number in the same type and size as an existing value.
    public func replacing(with number: Double) -> SMCValue? {
        guard number.isFinite else { return nil }
        switch type {
        case "flt ":
            let bits = Float(number).bitPattern
            return SMCValue(type: type, bytes: (0..<4).map { UInt8(truncatingIfNeeded: bits >> ($0 * 8)) })
        case "ui8 ":
            guard (0...255).contains(number) else { return nil }
            return SMCValue(type: type, bytes: [UInt8(number)])
        default:
            return nil
        }
    }

    private func littleEndian(_ count: Int) -> UInt64 {
        bytes.prefix(count).reversed().reduce(0) { $0 << 8 | UInt64($1) }
    }
}
