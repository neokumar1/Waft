import Foundation
import simd
import WaftCore

/// One Mac enclosure and what's inside it. Loaded from Resources/Macs/*.json.
///
/// Lengths are millimetres. The origin is the centre of the footprint on the desk:
/// x points right, y up and z towards the person using the Mac.
public struct MacBody: Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable { case laptop, box, display, tower }
    /// Which side you look in from. Macs that open at the bottom have their parts facing down.
    public enum CoverSide: String, Codable, Sendable { case top, bottom, back, side }
    public typealias Vector = [Float]
    /// What the camera sits in.
    public enum Cutout: String, Codable, Sendable { case notch, island }
    public enum FunctionRow: String, Codable, Sendable { case full, half, touchBar }

    public struct Shell: Codable, Sendable {
        public var width: Float
        public var depth: Float
        /// Closed, and without the feet, which is how Apple measures it.
        public var height: Float
        public var cornerRadius: Float
        /// Laptops: the thickness of the lid. Displays: the thickness of the panel.
        public var lid: Float?
        /// Laptops: how thick the base is at the front, for wedge shapes.
        public var frontHeight: Float?
        public var trackpad: Vector?
        public var cutout: Cutout?
        /// The lit area, from Apple's resolution and pixel density.
        public var screen: Vector?
        /// How round the screen's corners are, at the top and bottom.
        public var screenCorners: Vector?
        /// Laptops: the black border above the screen, where it isn't the same as at the sides.
        public var topBorder: Float?
        /// Laptops: how the base curves in underneath, as [how far in, how high]. The same for the lid's top edge.
        public var underside: Vector?
        public var lidEdge: Vector?
        /// Laptops: how wide the gap is that the lid drops into, and the notch for opening it.
        public var hingeGap: Float?
        public var fingerNotch: Float?
        /// Full-height keys unless it says otherwise.
        public var functionRow: FunctionRow?
        /// The keys sit in one black tray instead of separate holes.
        public var blackWell: Bool?
        public var speakerGrilles: Bool?
        public var lightKeyboard: Bool?
        /// Displays: panel height, and the height of the chin below the screen.
        public var panelHeight: Float?
        public var chin: Float?
        /// Desktops: how far the base lifts the case off the desk.
        public var foot: Float?
        /// Boxes: what the round base is like, and how wide it is at the desk and at the case.
        public var base: Base?
        public var baseWidth: Vector?
        /// Fine holes across the back of a box, as [width, height, middle], or along the bottom
        /// edge of a display, as [width, depth, middle].
        public var grille: Vector?
    }

    public enum Base: String, Codable, Sendable { case plain, perforated, slatted }

    /// Models that share a case can still differ a little. A piece is on every one of them unless it says otherwise.
    public protocol Varying {
        /// Only on Macs with this many fans.
        var fans: Int? { get }
        /// Not on these models.
        var except: [String]? { get }
    }

    public struct Port: Codable, Sendable, Varying {
        public enum Side: String, Codable, Sendable { case left, right, front, back, top, bottom }
        public enum Plug: String, Codable, Sendable {
            case usbC = "usb-c", usbA = "usb-a", hdmi, ethernet, power, mains, audio, vent
            /// Not holes: a round button, a status light, a panel that ports sit in, and the cover of a card slot.
            case button, light, panel, bracket
        }
        public var side: Side
        /// Only needed where the size doesn't give it away.
        public var plug: Plug?
        /// Distance along the side from its centre, and height above the desk. On the top and the bottom,
        /// distance to the right and to the front.
        public var at: Float
        public var y: Float
        public var width: Float
        public var height: Float
        public var fans: Int?
        public var except: [String]?
    }

    public struct Part: Codable, Sendable, Identifiable, Varying {
        public enum Kind: String, Codable, Sendable {
            case board, chip, pipe, fins, battery, storage, speaker, power, heatsink, spreader
            /// Fans: flat like a notebook's, deep like a Mac Studio's, or open like a Mac Pro's.
            case fan, blower, axial
            /// Several small metal boxes, such as the ports' housings. Listed in `cells`.
            case cans
            /// Round parts that stand on a board, such as capacitors. Listed in `cells`.
            case drums
            /// A flat black ribbon that follows `path`.
            case cable

            public var isFan: Bool { self == .fan || self == .blower || self == .axial }
        }
        /// What a part is made of, where it isn't obvious from its kind.
        public enum Tone: String, Codable, Sendable { case black, copper, silver, pale }
        public var id: String
        public var kind: Kind
        public var label: String?
        public var group: SensorGroup?
        public var at: Vector
        public var size: Vector
        /// Boards and plates: outline. Pipes and cables: centre line. Points are [x, z] from `at`.
        public var path: [Vector]?
        /// Fans: which fan this is, counting from zero.
        public var fan: Int?
        /// Degrees around x. 90 makes a part face the front, -90 the back.
        public var tilt: Float?
        /// Degrees around z. 90 makes a part face left.
        public var roll: Float?
        public var tone: Tone?
        /// Fans: the housing's mouth, as [width, how far it reaches back from the housing's centre], and how far
        /// it sits to the right if it isn't in the middle.
        public var outlet: Vector?
        /// Fans: how far to the right the blades sit in their housing, if they aren't in the middle.
        public var offset: Float?
        /// Fans: which way the mouth points, in degrees from the back, and the radius of the inlet.
        public var turn: Float?
        public var inlet: Float?
        /// Fans: false for one that turns the other way, seen from the side where air goes in.
        public var clockwise: Bool?
        /// Cans: [x, z, width, depth] for each. Drums: [x, z, diameter, height].
        public var cells: [Vector]?
        /// Heatsinks that curve around a fan, as [inner radius, outer radius, from, to].
        /// Degrees, with 0 at the front and 90 on the right.
        public var arc: Vector?
        /// Lies over the chip, so it fades when you pick something beneath it.
        public var above: Bool?
        public var fans: Int?
        public var except: [String]?
    }

    /// A bundle of moving air, from an opening to a fan or from a fan to an opening. This only says where it
    /// goes. How air looks is the same on every Mac, and decided in Airflow.swift.
    public struct Flow: Codable, Sendable, Varying {
        public enum Role: String, Codable, Sendable { case intake, exhaust }
        /// A line across the bundle, which every strand crosses in the same order.
        public struct Gate: Codable, Sendable {
            /// Both ends of a straight line.
            public var from: Vector?
            public var to: Vector?
            /// Or part of a circle that lies flat, from and to in degrees. 0 is the front and 90 the right.
            public var middle: Vector?
            public var radius: Float?
            public var arc: Vector?
            /// How tall the bundle is here.
            public var height: Float?
        }
        public var role: Role
        public var fan: Int
        /// In the order the air passes. An intake starts at its opening, an exhaust ends there.
        /// Air finds its own way around the fan.
        public var path: [Gate]
        /// Which way a straight opening faces. A round one faces outwards all the way round.
        public var out: Vector?
        public var fans: Int?
        public var except: [String]?

        /// Where air crosses the case.
        var opening: Gate? { role == .intake ? path.first : path.last }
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
    /// How many fans the fullest version has.
    public var fanCount: Int { Set(parts.compactMap(\.fan)).count }

    /// How tall it stands, for the camera. A notebook counts with its lid open.
    var height: Float { kind == .laptop ? shell.depth * 0.62 : shell.height }

    /// How far it reaches from its middle.
    var radius: Float {
        (shell.width * shell.width + shell.depth * shell.depth + height * height).squareRoot() / 2
    }

    /// In a Mac that opens at the bottom, parts hang upside down.
    func hangs(_ part: Part) -> Bool { cover == .bottom && part.tilt == nil && part.roll == nil }

    /// Parts are described lying on their backs. This is how one stands or hangs in the Mac.
    func orientation(of part: Part) -> simd_quatf {
        simd_quatf(angle: hangs(part) ? .pi : (part.roll ?? 0) * .pi / 180, axis: [0, 0, 1])
            * simd_quatf(angle: (part.tilt ?? 0) * .pi / 180, axis: [1, 0, 0])
    }

    private func keeping(_ belongs: (any Varying) -> Bool) -> MacBody {
        var body = self
        body.ports.removeAll { !belongs($0) }
        body.parts.removeAll { !belongs($0) }
        body.flows.removeAll { !belongs($0) }
        return body
    }

    /// Without what this model doesn't have.
    func fitted(to model: String) -> MacBody { keeping { $0.except?.contains(model) != true } }

    /// Without what only Macs with another number of fans have. A Mac that doesn't say is taken for the fullest version.
    func fitted(fans count: Int) -> MacBody {
        let count = count > 0 ? count : fanCount
        return keeping { piece in
            let own = (piece as? Part)?.fan ?? (piece as? Flow)?.fan
            return piece.fans ?? count == count && own.map { $0 < count } ?? true
        }
    }
}

public enum MacBodies {
    /// Waft carries its models inside itself. Built with the tools of macOS 26, `Bundle.module` doesn't look there, only beside
    /// `Contents` and in the folder where Waft was built, and it ends the app if both are missing, as on everyone else's Mac.
    private static let resources = Bundle.main.url(forResource: "Waft_WaftStage", withExtension: "bundle").flatMap(Bundle.init(url:)) ?? .module

    public static let all: [MacBody] = {
        guard let folder = resources.url(forResource: "Macs", withExtension: nil),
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
        if let exact = all.first(where: { $0.models.contains(model) }) { return exact.fitted(to: model) }
        return all
            .filter { body in body.match.map { $0.allSatisfy(marketingName.contains) } ?? false }
            .max { ($0.match?.count ?? 0) < ($1.match?.count ?? 0) }
    }
}
