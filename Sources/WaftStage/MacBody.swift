import Foundation
import WaftCore

/// One Mac enclosure and what's inside it. Loaded from Resources/Macs/*.json.
///
/// Lengths are millimetres. The origin is the centre of the footprint on the desk:
/// x points right, y up and z towards the person using the Mac.
public struct MacBody: Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case laptop, box, display, tower }
    public enum CoverSide: String, Codable, Sendable { case top, back, side }
    public typealias Vector = [Float]
    /// What the camera sits in.
    public enum Cutout: String, Codable, Sendable { case notch, island }
    public enum FunctionRow: String, Codable, Sendable { case full, half, touchBar }

    public struct Shell: Codable, Sendable {
        public var width: Float
        public var depth: Float
        public var height: Float
        public var cornerRadius: Float
        /// Laptops: the thickness of the lid. Displays: the thickness of the panel.
        public var lid: Float?
        /// Laptops: base height at the front, for wedge shapes.
        public var frontHeight: Float?
        public var trackpad: Vector?
        public var cutout: Cutout?
        /// The lit area, from Apple's resolution and pixel density.
        public var screen: Vector?
        /// Full-height keys unless it says otherwise.
        public var functionRow: FunctionRow?
        /// The keys sit in one black tray instead of separate holes.
        public var blackWell: Bool?
        public var speakerGrilles: Bool?
        public var lightKeyboard: Bool?
        /// Displays: panel height, and the height of the chin below the screen.
        public var panelHeight: Float?
        public var chin: Float?
        /// Boxes: how far the round base lifts the case off the desk.
        public var foot: Float?
    }

    public struct Port: Codable, Sendable {
        public enum Side: String, Codable, Sendable { case left, right, front, back }
        public var side: Side
        /// Distance along the side from its centre, and height above the desk.
        public var at: Float
        public var y: Float
        public var width: Float
        public var height: Float
    }

    public struct Part: Codable, Sendable, Identifiable {
        public enum Kind: String, Codable, Sendable {
            case board, chip, pipe, fins, fan, blower, battery, storage, speaker, power, heatsink, spreader
        }
        public var id: String
        public var kind: Kind
        public var label: String?
        public var group: SensorGroup?
        public var at: Vector
        public var size: Vector
        /// Boards: outline. Pipes: centre line. Points are [x, z].
        public var path: [Vector]?
        /// Fans: which fan this is, counting from zero.
        public var fan: Int?
        /// Degrees around x. 90 makes a part face the front, -90 the back.
        public var tilt: Float?
        /// Degrees around z. 90 makes a part face left.
        public var roll: Float?
    }

    public struct Flow: Codable, Sendable {
        public enum Role: String, Codable, Sendable { case intake, exhaust }
        public var role: Role
        public var fan: Int?
        public var width: Float
        public var path: [Vector]
    }

    public struct View: Codable, Sendable {
        public var yaw: Float
        public var pitch: Float
    }

    public var name: String
    public var kind: Kind
    public var models: [String]
    /// Models someone has checked against the real hardware.
    public var verified: [String]
    /// Where the dimensions come from.
    public var source: String
    /// Words that identify this body in a marketing name, for Macs newer than this file.
    public var match: [String]?
    public var shell: Shell
    public var cover: CoverSide
    public var outside: View
    public var inside: View
    public var ports: [Port]
    public var parts: [Part]
    public var flows: [Flow]

    public var id: String { name }
    public var fanCount: Int { Set(parts.compactMap(\.fan)).count }
}

public enum MacBodies {
    public static let all: [MacBody] = {
        guard let folder = Bundle.module.url(forResource: "Macs", withExtension: nil),
              let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
        else { return [] }
        return files.filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
            .compactMap { try? load($0) }
    }()

    static func load(_ url: URL) throws -> MacBody {
        try JSONDecoder().decode(MacBody.self, from: Data(contentsOf: url))
    }

    /// The body for a Mac: by model identifier, then by name for Macs newer than Waft.
    public static func body(model: String, marketingName: String) -> MacBody? {
        if let exact = all.first(where: { $0.models.contains(model) }) { return exact }
        return all
            .filter { body in body.match.map { $0.allSatisfy(marketingName.contains) } ?? false }
            .max { ($0.match?.count ?? 0) < ($1.match?.count ?? 0) }
    }
}
