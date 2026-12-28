import RealityKit
import SwiftUI

extension MacBody.Port {
    /// What goes in, worked out from the size where the file doesn't say.
    var kind: Plug? {
        if let plug { return plug }
        let long = max(width, height), short = min(width, height)
        if (8...9.2).contains(long), (2.4...3.3).contains(short) { return .usbC }
        if (3.5...4.2).contains(long), short == long { return .audio }
        if (14...16).contains(long), (4...6).contains(short) { return .hdmi }
        return nil
    }
}

/// Ports, vents and buttons, with the part of each that you'd see looking in.
extension MacBuilder {
    private enum Finishing: CaseIterable {
        case panel, frame, hole, rim, tongue, mark, pin, lamp

        @MainActor func material(_ finish: Finish) -> any RealityKit.Material {
            switch self {
            case .panel: Materials.surface([0.075, 0.075, 0.08], roughness: 0.42)
            case .frame: Materials.surface([0.62, 0.62, 0.63], metallic: 0.2, roughness: 0.4)
            case .hole: Materials.opening
            case .rim: Materials.surface([0.13, 0.13, 0.135], roughness: 0.45)
            case .tongue: Materials.surface([0.24, 0.24, 0.25], roughness: 0.5)
            case .mark: Materials.surface([0.42, 0.42, 0.43], roughness: 0.5)
            case .pin: Materials.surface([0.72, 0.72, 0.72], metallic: 1, roughness: 0.3)
            case .lamp: UnlitMaterial(color: .init(white: 0.98, alpha: 1))
            }
        }

        /// How far it stands out from the case, in millimetres. Just enough that none of them flicker.
        var rise: Float {
            switch self {
            case .panel: 0.05
            case .frame: 0.10
            case .hole: 0.16
            case .rim, .tongue, .mark, .lamp: 0.24
            case .pin: 0.30
            }
        }
    }

    func addPorts() {
        var pieces: [Finishing: [Entity]] = [:]
        // A notebook's ports are in the half that stays. Everywhere else they're cut into the part that turns to glass.
        let parent = body.kind == .laptop ? root : cover
        for port in body.ports {
            if port.plug == .panel, body.kind == .box {
                let panel = wrapped(port)
                parent.addChild(panel)
                pieces[.panel, default: []].append(panel)
                continue
            }
            let holder = Entity()
            let (place, turn, lean) = spot(of: port)
            let isOnBlack = port.side == .bottom || body.ports.contains { $0.plug == .panel && $0.side == port.side }
            holder.position = place * Meshes.mm
            // Lying flat, an opening faces up. Tip it forwards, then turn it to its side of the case.
            holder.orientation = simd_quatf(angle: turn, axis: [0, 1, 0]) * simd_quatf(angle: .pi / 2 + lean, axis: [1, 0, 0])
            parent.addChild(holder)
            for (look, path) in Self.shapes(of: port, isOnBlack: isOnBlack) where !path.isEmpty {
                let piece = Meshes.raise(path, height: 0.5, segments: 4)
                holder.addChild(piece.placed(0, look.rise - 0.5, 0))
                pieces[look, default: []].append(piece)
            }
        }
        whenRaised.append { [finish, pieces] in
            for look in Finishing.allCases {
                guard let entities = pieces[look], let joined = Meshes.join(entities, in: parent) else { continue }
                joined.paint(look.material(finish))
                joined.name = Seen.solid
                parent.addChild(joined)
                entities.forEach { $0.removeFromParent() }
            }
        }
    }

    /// Where a port is, in millimetres, how far round the case it faces, and how much it leans.
    private func spot(of port: MacBody.Port) -> (place: SIMD3<Float>, turn: Float, lean: Float) {
        let turn: Float = switch port.side {
        case .front: 0
        case .right: .pi / 2
        case .back: .pi
        case .left: -.pi / 2
        case .top, .bottom: 0
        }
        if port.side == .bottom { return ([port.at, (shell.foot ?? 3) + 1.2, port.y], 0, .pi / 2) }
        if port.side == .top { return ([port.at, body.kind == .tower ? shell.height - Self.handles : shell.height, port.y], 0, -.pi / 2) }
        if body.kind == .laptop {
            // A notebook's base curves in underneath, and its lowest openings follow it.
            let (inset, lean) = NotebookBase(shell).side(at: port.y)
            let half = SIMD2(shell.width, shell.depth) / 2 - inset - 0.08
            return switch port.side {
            case .front: ([port.at, port.y, half.y], turn, lean)
            case .back: ([port.at, port.y, -half.y], turn, lean)
            case .right: ([half.x, port.y, port.at], turn, lean)
            default: ([-half.x, port.y, port.at], turn, lean)
            }
        }
        if body.kind == .display {
            return switch port.side {
            case .left: ([-shell.width / 2, port.y, port.at], turn, 0)
            case .right: ([shell.width / 2, port.y, port.at], turn, 0)
            default: ([port.at, port.y, (port.side == .front ? 1 : -1) * (shell.lid ?? 11.5) / 2], turn, 0)
            }
        }
        // Round corners start further in than you'd think, and ports near them turn with the case.
        let outline = Meshes.ring(width: shell.width, depth: shell.depth, radius: shell.cornerRadius)
        let isAcross = port.side == .front || port.side == .back, sign: Float = port.side == .front || port.side == .right ? 1 : -1
        func along(_ point: SIMD2<Float>) -> Float { isAcross ? point.x : point.y }
        func out(_ point: SIMD2<Float>) -> Float { (isAcross ? point.y : point.x) * sign }
        for index in outline.indices {
            let a = outline[index], b = outline[(index + 1) % outline.count]
            guard out(a) > 0, out(b) > 0, abs(along(b) - along(a)) > 0.001,
                  (min(along(a), along(b))...max(along(a), along(b))).contains(port.at) else { continue }
            let point = a + (b - a) * (port.at - along(a)) / (along(b) - along(a))
            var normal = normalize(SIMD2(b.y - a.y, a.x - b.x))
            if dot(normal, point) < 0 { normal = -normal }
            return ([point.x, port.y, point.y], atan2(normal.x, normal.y), 0)
        }
        return (isAcross ? [port.at, port.y, sign * shell.depth / 2] : [sign * shell.width / 2, port.y, port.at], turn, 0)
    }

    /// A panel across the back of a box, which follows it round the corners.
    private func wrapped(_ port: MacBody.Port) -> Entity {
        let rise = Finishing.panel.rise * 2, w = shell.width, d = shell.depth, r = shell.cornerRadius
        let band = Meshes.outline(width: w + rise, depth: d + rise, radius: r).subtracting(Meshes.outline(width: w - 2, depth: d - 2, radius: r - 1))
            .intersection(Path(CGRect(x: CGFloat(port.at - port.width / 2), y: CGFloat(-d / 2 - 1), width: CGFloat(port.width), height: CGFloat(r * 1.4))))
        return Meshes.raise(band, height: port.height).placed(0, port.y - port.height / 2, 0)
    }

    /// Everything you'd see of a port from straight on, with y pointing down.
    private static func shapes(of port: MacBody.Port, isOnBlack: Bool) -> [(Finishing, Path)] {
        let w = CGFloat(port.width), h = CGFloat(port.height)
        let isUpright = h > w, long = max(w, h), short = min(w, h)
        func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat, _ radius: CGFloat = 0) -> Path {
            Path(roundedRect: CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height), cornerRadius: radius)
        }
        func dot(_ x: CGFloat, _ y: CGFloat, _ radius: CGFloat) -> Path { rect(x, y, radius * 2, radius * 2, radius) }
        /// Measured along the long side, whichever way up the port is.
        func strip(_ across: CGFloat, _ length: CGFloat, _ thickness: CGFloat) -> Path {
            isUpright ? rect(across, 0, thickness, length, 0.2) : rect(0, across, length, thickness, 0.2)
        }

        switch port.kind {
        case .usbC:
            return [(.hole, rect(0, 0, w, h, short / 2)), (.tongue, strip(0, long * 0.70, 0.65))]
        case .usbA:
            return [(.hole, rect(0, 0, w, h, 0.5)), (.tongue, strip(-short * 0.20, long * 0.86, short * 0.26))]
        case .hdmi:
            var outline = Path()
            outline.addLines([CGPoint(x: -w / 2, y: -h / 2), CGPoint(x: w / 2, y: -h / 2), CGPoint(x: w / 2, y: h * 0.12), CGPoint(x: w / 2 - h * 0.38, y: h / 2),
                              CGPoint(x: -w / 2 + h * 0.38, y: h / 2), CGPoint(x: -w / 2, y: h * 0.12)])
            outline.closeSubpath()
            return [(.hole, outline), (.tongue, strip(-h * 0.08, w * 0.74, 0.8))]
        case .ethernet:
            let contacts = (0..<8).reduce(into: Path()) { $0.addPath(rect((CGFloat($1) - 3.5) * w * 0.083, h * 0.34, w * 0.03, h * 0.13)) }
            return [(.hole, rect(0, 0, w, h, 0.8)), (.tongue, contacts)]
        case .power where w == h:
            // Round, with a magnet around one pin.
            return [(.rim, dot(0, 0, w / 2).subtracting(dot(0, 0, w * 0.36))), (.hole, dot(0, 0, w * 0.36)), (.pin, dot(0, 0, w * 0.12))]
        case .power where h > 14:
            // Three lobes with a pin in each.
            let lobes: [(CGFloat, CGFloat, CGFloat)] = [(-w * 0.227, -h * 0.145, w * 0.27), (w * 0.227, -h * 0.145, w * 0.27), (0, h * 0.12, w * 0.29)]
            func trefoil(_ inset: CGFloat) -> Path {
                lobes.dropFirst().reduce(dot(lobes[0].0, lobes[0].1, lobes[0].2 - inset)) { $0.union(dot($1.0, $1.1, $1.2 - inset)) }
            }
            return [(.rim, trefoil(0).subtracting(trefoil(1.7))), (.hole, trefoil(1.7)),
                    (.tongue, lobes.reduce(into: Path()) { $0.addPath(dot($1.0, $1.1, 2).subtracting(dot($1.0, $1.1, 1.3))) }),
                    (.pin, lobes.reduce(into: Path()) { $0.addPath(dot($1.0, $1.1, 1.1)) })]
        case .power:
            return [(.hole, rect(0, 0, w, h, h / 2)), (.pin, [-1, 1].reduce(into: Path()) { $0.addPath(dot($1 * w * 0.21, 0, h * 0.10)) })]
        case .mains:
            // A socket for a thick cable, with two corners cut off and three flat pins.
            var socket = Path()
            socket.addLines([CGPoint(x: -w / 2, y: -h / 2), CGPoint(x: w / 2, y: -h / 2), CGPoint(x: w / 2, y: h * 0.18), CGPoint(x: w * 0.30, y: h / 2),
                             CGPoint(x: -w * 0.30, y: h / 2), CGPoint(x: -w / 2, y: h * 0.18)])
            socket.closeSubpath()
            let pins = [(-w * 0.27, -h * 0.02), (w * 0.27, -h * 0.02), (0, h * 0.20)].reduce(into: Path()) { $0.addPath(rect($1.0, $1.1, 1.8, 3.6)) }
            return [(.rim, rect(0, 0, w + 11, h + 9, 3).subtracting(rect(0, 0, w + 10, h + 8, 2.5))), (.hole, socket), (.pin, pins)]
        case .audio:
            return [(.hole, dot(0, 0, w / 2)), (.tongue, dot(0, 0, w * 0.40).subtracting(dot(0, 0, w * 0.32)))]
        case .vent:
            let ribs = stride(from: -w / 2 + 2.2, to: w / 2 - 1.6, by: 2.2).reduce(into: Path()) { $0.addPath(rect($1, 0, 0.75, h - 0.6)) }
            return [(.hole, rect(0, 0, w, h, h * 0.3)), (.rim, ribs)]
        case .button:
            // The gap around it, and the power symbol.
            var symbol = Path()
            symbol.addArc(center: .zero, radius: CGFloat(w * 0.2), startAngle: .degrees(-55), endAngle: .degrees(235), clockwise: false)
            symbol.move(to: CGPoint(x: 0, y: CGFloat(-w * 0.26)))
            symbol.addLine(to: CGPoint(x: 0, y: CGFloat(-w * 0.06)))
            let line = symbol.strokedPath(StrokeStyle(lineWidth: CGFloat(w * 0.045), lineCap: .round))
            return [(isOnBlack ? .tongue : .hole, dot(0, 0, w / 2).subtracting(dot(0, 0, w / 2 - 0.28))), (isOnBlack ? .mark : .rim, line)]
        case .light:
            return [(.lamp, dot(0, 0, w / 2))]
        case .bracket:
            return [(.rim, rect(0, 0, w, h, 2).subtracting(rect(0, 0, w - 1.6, h - 1.6, 1.4)))]
        case .panel:
            return [(.panel, rect(0, 0, w, h, 8)), (.frame, rect(0, 0, w, h, 8).subtracting(rect(0, 0, w - 5, h - 5, 5.5)))]
        case nil:
            return [(.hole, rect(0, 0, w, h, short * (long < 20 ? 0.5 : 0.3)))]
        }
    }
}
