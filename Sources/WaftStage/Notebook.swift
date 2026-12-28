import RealityKit
import SwiftUI

/// The shape of a notebook's base, measured from Apple's front and side views.
/// Lengths are millimetres, and heights are above the desk.
struct NotebookBase {
    /// The rubber feet, which Apple leaves out of a Mac's height.
    static let feet: Float = 1.6
    /// The lid drops down behind the deck, so the base is this much shorter there.
    static let step: Float = 3.6
    /// The thickness of the case: thin underneath, solid at the sides.
    private static let skin: Float = 1.2, wall: Float = 3.5

    let width: Float
    let depth: Float
    let radius: Float
    /// At the back. Wedge shapes get thinner towards the front.
    let thickness: Float
    let slope: Float
    /// The curve underneath, as how far in it reaches and how high.
    let underside: SIMD2<Float>
    let notch: Float
    /// The width of the gap at the back that the lid drops into.
    let gap: Float

    init(_ shell: MacBody.Shell) {
        width = shell.width
        depth = shell.depth
        radius = shell.cornerRadius
        thickness = shell.height - (shell.lid ?? 4)
        slope = (thickness - (shell.frontHeight ?? thickness)) / shell.depth
        underside = shell.underside.map { [$0[0], $0[1]] } ?? SIMD2(repeating: min(5, thickness * 0.5))
        notch = shell.fingerNotch ?? 54
        gap = shell.hingeGap ?? shell.width * 0.776
    }

    /// The height of the deck at the back.
    var top: Float { Self.feet + thickness }

    private func thickness(at z: Float) -> Float { thickness - slope * (z + depth / 2) }

    private func ring(inset: Float, step: Float = 0, stops: [Float] = [], height: (SIMD2<Float>) -> Float) -> [SIMD3<Float>] {
        Meshes.ring(width: width - inset * 2, depth: depth - inset * 2 - step, radius: max(radius - inset, 1), z: step / 2, stops: stops,
                    backStops: stops.isEmpty ? [] : [-gap / 2, -gap / 2 + 0.05, gap / 2 - 0.05, gap / 2])
            .map { [$0.x, Self.feet + height($0), $0.y] }
    }

    /// The curve from flat underneath, at 0, to the upright side, at 90 degrees.
    private func curve(_ share: Float, inside: Float, stops: [Float] = []) -> [SIMD3<Float>] {
        let angle = share * .pi / 2
        let normal = normalize(SIMD2(sin(angle) * underside.y, cos(angle) * underside.x))
        return ring(inset: underside.x * (1 - sin(angle)) + normal.x * inside, stops: stops) { point in
            let flatten = min(1, thickness(at: point.y) * 0.9 / underside.y)
            let height = underside.y * (1 - cos(angle)) * flatten + normal.y * inside
            // The inside stays under the deck, which comes close at the front of a wedge.
            return inside > 0 ? min(height, thickness(at: point.y) - 2) : height
        }
    }

    private static let curveSteps = 9

    /// The whole outside, from the desk to the edge of the deck.
    func outside() -> [[SIMD3<Float>]] {
        // The finger notch: how deep it is at x, from 0 to 1. Its lower corners are round.
        func depth(_ x: Float) -> Float {
            let along = min(max((notch / 2 - abs(x)) / 4, 0), 1)
            return sqrt(1 - (1 - along) * (1 - along))
        }
        let half = notch / 2
        let bend: [Float] = [0, 0.08, 0.3, 0.7, 1.3, 2.1, 3, 4]
        let stops = bend.map { -half + $0 } + bend.reversed().map { half - $0 }
        var rings = (0...Self.curveSteps).map { curve(Float($0) / Float(Self.curveSteps), inside: 0, stops: stops) }
        // Where the back steps in, below the edge of the lid.
        func ledge(_ point: SIMD2<Float>) -> Float { max(thickness(at: point.y) - 5, min(underside.y, thickness(at: point.y) * 0.9) + 0.02) }
        rings.append(ring(inset: 0, stops: stops, height: ledge))
        rings.append(ring(inset: 0, step: Self.step, stops: stops, height: ledge))
        // The top edge has a fine bevel, which opens into a scoop at the notch.
        let side = ring(inset: 0, step: Self.step, stops: stops) { thickness(at: $0.y) - 0.35 }
        let edge = ring(inset: 0.35, step: Self.step, stops: stops) { thickness(at: $0.y) }
        func isFront(_ point: SIMD3<Float>) -> Bool { point.z > self.depth / 2 - 1 }
        // The back stays low where the lid drops in.
        func sinks(_ point: SIMD3<Float>) -> Bool { point.z < -self.depth / 2 + Self.step + 1 && abs(point.x) < gap / 2 - 0.02 }
        let low = side.map { isFront($0) ? $0 - [0, 3.5 * depth($0.x), 0] : sinks($0) ? $0 - [0, 4.3, 0] : $0 }
        let high = edge.map { isFront($0) ? $0 - [0, 0, 3.4 * depth($0.x)] : sinks($0) ? $0 - [0, 4.6, 0] : $0 }
        let middle = zip(low, high).map { a, b in (a + b) / 2 - (isFront(a) ? [0, 0.55, 0.55] * depth(a.x) : .zero) }
        return rings + [low, middle, high]
    }

    /// Where `outside()` turns sharply.
    static let creases: Set<Int> = [curveSteps + 1, curveSteps + 2, curveSteps + 3]

    /// The floor inside, and the curve up from it.
    func lining() -> [[SIMD3<Float>]] {
        (0...Self.curveSteps).map { curve(Float($0) / Float(Self.curveSteps), inside: Self.skin + (Self.wall - Self.skin) * sin(Float($0) / Float(Self.curveSteps) * .pi / 2)) }
    }

    /// The upright walls inside.
    func walls() -> [[SIMD3<Float>]] {
        [curve(1, inside: Self.wall), ring(inset: Self.wall, step: Self.step) { thickness(at: $0.y) - 0.3 }]
    }

    /// The outside at a height above the desk: how far in it is, and how far it leans under.
    func side(at height: Float) -> (inset: Float, lean: Float) {
        let up = max(height - Self.feet, 0)
        guard up < underside.y else { return (0, 0) }
        let angle = acos(1 - up / underside.y)
        return (underside.x * (1 - sin(angle)), atan2(cos(angle) * underside.x, sin(angle) * underside.y))
    }
}

extension MacBuilder {
    private static func path(_ ring: [SIMD3<Float>]) -> Path {
        Path { path in
            path.addLines(ring.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.z)) })
            path.closeSubpath()
        }
    }

    func buildLaptop() async {
        let base = NotebookBase(shell)
        let w = shell.width, d = shell.depth
        let metal = Materials.aluminium(finish)
        outline.core = Meshes.prism(width: w, depth: d, radius: shell.cornerRadius, from: 0, to: base.top)

        // The base: an outside, walls and a dark floor, so there's room for the insides.
        let outside = base.outside()
        let shellSkin = await Meshes.skin(outside, creases: NotebookBase.creases, floor: true)
        let walls = await Meshes.skin(base.walls(), inward: true)
        if let tub = await Meshes.join([shellSkin, walls], in: root) {
            tub.paint(metal)
            root.addChild(tub)
        }
        let lining = await Meshes.skin(base.lining(), floor: true, inward: true)
        lining.paint(Self.liner)
        root.addChild(lining)
        await addFeet()

        /// Lies on the deck, which tips forwards on wedge shapes. Heights are from its surface.
        func onDeck(_ entity: Entity, _ y: Float, _ z: Float = 0, x: Float = 0, in parent: Entity? = nil) {
            let pivot = Entity().placed(0, base.top, -d / 2)
            pivot.orientation = simd_quatf(angle: atan(base.slope), axis: [1, 0, 0])
            pivot.addChild(entity.placed(x, y, z + d / 2))
            (parent ?? cover).addChild(pivot)
        }

        // The cut edge under the deck. Matte, so it doesn't glare when seen from above.
        let brim = Self.path(outside[outside.count - 1])
        let edge = await Meshes.raise(brim.subtracting(Self.path(base.walls()[1])), height: 0.15)
        edge.paint(Self.edge)
        onDeck(edge, -0.45, in: insides)

        // The keyboard and trackpad sit an even distance from the front and each other.
        let keyboard = Keyboard(functionRow: shell.functionRow ?? .full)
        let pad = shell.trackpad ?? [130, 80]
        let keysDepth = Float(keyboard.size.height)
        let margin = min(d > 230 ? 8 : 6.6, (d - keysDepth - pad[1] - 15.6) / 2)
        let padZ = d / 2 - margin - pad[1] / 2
        let keyboardZ = padZ - pad[1] / 2 - margin - keysDepth / 2

        let gap = base.gap
        let hingeGap = Path(roundedRect: CGRect(x: CGFloat(-gap / 2), y: CGFloat(-d / 2 - 4), width: CGFloat(gap), height: 11.6), cornerRadius: 0.8)
        let well = Meshes.outline(width: Float(keyboard.size.width), depth: keysDepth, radius: 2.6).offsetBy(dx: 0, dy: CGFloat(keyboardZ))
        let padHole = Meshes.outline(width: pad[0], depth: pad[1], radius: 4.5).offsetBy(dx: 0, dy: CGFloat(padZ))
        let deck = await Meshes.raise(brim.subtracting(hingeGap).subtracting(well).subtracting(padHole), height: 1.8)
        deck.paint(metal)
        deck.name = Seen.faint
        onDeck(deck, -1.8)
        // Under the gap, the hinge's black cover.
        let hingeCover = await Meshes.slab(width: gap + 3, depth: 5.4, height: 3, radius: 0.5, chamfer: 0)
        hingeCover.paint(Materials.opening)
        onDeck(hingeCover, -4.9, -d / 2 + 6.5, in: root)

        let wellFloor = await Meshes.raise(well, height: 0.3)
        // Without the black tray, the keys sit in a hollow in the aluminium, which they keep in shadow.
        wellFloor.paint(shell.blackWell == true ? Materials.opening : Materials.aluminium(finish, shade: 0.62))
        onDeck(wellFloor, -1.7)
        let keys = await Meshes.raise(keyboard.outline, height: 1.2, chamfer: 0.22, topOnly: true, segments: 2)
        let isLight = shell.lightKeyboard == true
        keys.paint(isLight ? Materials.surface([0.82, 0.82, 0.82], roughness: 0.6) : Materials.keys)
        onDeck(keys, -1.4, keyboardZ)
        if let legends = Textures.legends(keyboard, ink: isLight ? NSColor(white: 0.32, alpha: 1) : NSColor(white: 0.93, alpha: 1)) {
            let print = ModelEntity(mesh: .generatePlane(width: Float(keyboard.size.width) * Meshes.mm, depth: keysDepth * Meshes.mm), materials: [Self.decal(legends)])
            onDeck(print, -0.14, keyboardZ)
        }

        let trackpad = await Meshes.raise(Meshes.outline(width: pad[0] - 1, depth: pad[1] - 1, radius: 4), height: 1.6)
        trackpad.paint(metal)
        onDeck(trackpad, -1.63, padZ)
        // A shallow seam around it. A deeper one would be too thin to draw evenly from afar.
        let seam = await Meshes.raise(padHole, height: 1)
        seam.paint(Materials.aluminium(finish, shade: 0.72))
        onDeck(seam, -1.14)

        let side = w / 2 - Float(keyboard.size.width) / 2, grilleWidth = min(22, side - 6)
        if shell.speakerGrilles == true, let holes = Textures.holes(width: grilleWidth, height: keysDepth - 2, pitch: 1.15, radius: 0.28) {
            for direction in [-1, 1] as [Float] {
                let grille = ModelEntity(mesh: .generatePlane(width: grilleWidth * Meshes.mm, depth: (keysDepth - 2) * Meshes.mm), materials: [Self.decal(holes, opacity: 0.32)])
                onDeck(grille, 0.05, keyboardZ, x: direction * (w / 2 - side / 2))
            }
        }

        // Colours from the screen, falling on the deck in front of it.
        let glowWidth = w - 3, glowDepth = d - 9
        let thrown = ModelEntity(mesh: .generatePlane(width: glowWidth * Meshes.mm, depth: glowDepth * Meshes.mm), materials: [])
        onDeck(thrown, 0.12, d / 2 - 1 - glowDepth / 2)
        glow = (thrown, CGRect(x: CGFloat((glowWidth - Float(keyboard.size.width)) / 2 / glowWidth), y: CGFloat((keyboardZ - keysDepth / 2 + d / 2 - 8) / glowDepth),
                               width: keyboard.size.width / CGFloat(glowWidth), height: CGFloat(keysDepth / glowDepth)))

        await addLid(to: base)
    }

    /// The lid, open at a comfortable angle, with its lower edge out of sight behind the deck.
    private func addLid(to base: NotebookBase) async {
        let w = shell.width, r = shell.cornerRadius, thickness = shell.lid ?? 4
        let depth = shell.depth - 3.2, sunk: Float = 3.2
        let hinge = Entity().placed(0, base.top, -shell.depth / 2 + 3.3)
        hinge.orientation = simd_quatf(angle: -112 * .pi / 180, axis: [1, 0, 0])
        cover.addChild(hinge)

        // Lying flat, the lid's inside faces down and its far edge is the top.
        func ring(_ inset: Float, _ y: Float) -> [SIMD3<Float>] {
            Meshes.ring(width: w - inset * 2, depth: depth - inset * 2, radius: max(r - inset, 1), z: depth / 2 - sunk).map { [$0.x, y, $0.y] }
        }
        outline.rest = (ring(0, 0) + ring(0, thickness)).map { hinge.convert(position: $0 * Meshes.mm, to: root) }
        let edge = shell.lidEdge ?? [1.5, 1.5], steps = 6
        let rounding = (0...steps).map { step in
            let angle = Float(step) / Float(steps) * .pi / 2
            return ring(edge[0] * (1 - cos(angle)), thickness - edge[1] * (1 - sin(angle)))
        }
        let back = await Meshes.skin([ring(1.4, 0), ring(0, 0)] + rounding, creases: [1], roof: true)
        back.paint(Materials.aluminium(finish))
        back.name = Seen.faint
        hinge.addChild(back)

        let screen = shell.screen ?? [w - 22, depth - 28]
        let border = (w - screen[0]) / 2
        let screenEnd = depth - sunk - (shell.topBorder ?? border), screenStart = screenEnd - screen[1]
        // Dark metal frames the glass and shows as a strip below it. Only the newest screens cover it.
        let frame = await Meshes.raise(Meshes.outline(width: w - 1.6, depth: depth - 1.6, radius: r - 0.8).offsetBy(dx: 0, dy: CGFloat(depth / 2 - sunk)), height: 0.3)
        frame.paint(Materials.strip)
        hinge.addChild(frame.placed(0, -0.1, 0))
        let isAllGlass = shell.cutout == .island
        let glassStart = isAllGlass ? 1.4 - sunk : screenStart - 4.8
        let glassEnd = depth - sunk - 1.4, round = CGFloat(r - 1.4), low = isAllGlass ? round : 0.4
        let glass = await Meshes.raise(
            Path(roundedRect: CGRect(x: CGFloat(-w / 2 + 1.4), y: CGFloat(glassStart), width: CGFloat(w - 2.8), height: CGFloat(glassEnd - glassStart)),
                 cornerRadii: .init(topLeading: low, bottomLeading: round, bottomTrailing: round, topTrailing: low), style: .continuous),
            // Next to nothing, because a thicker edge would glint in a few pixels here and there.
            height: 0.002)
        glass.paint(Materials.glass)
        hinge.addChild(glass.placed(0, -0.2, 0))
        let corners = shell.screenCorners ?? (shell.cutout == nil ? [0.4, 0.4] : [4.5, isAllGlass ? 4 : 0])
        addScreen(.init(width: screen[0], height: screen[1], top: corners[0], bottom: corners[1], cutout: shell.cutout), to: hinge) {
            $0.orientation = simd_quatf(angle: .pi, axis: [1, 0, 0])
            _ = $0.placed(0, -0.27, (screenStart + screenEnd) / 2)
        }
    }

    /// Four low rubber feet, a little narrower at the desk.
    private func addFeet() async {
        func circle(_ radius: Float, _ y: Float) -> [SIMD3<Float>] {
            (0..<28).map { let angle = Float($0) / 28 * 2 * .pi; return [sin(angle) * radius, y, cos(angle) * radius] }
        }
        var feet: [Entity] = []
        for x in [-1, 1] as [Float] {
            for z in [-1, 1] as [Float] {
                let foot = await Meshes.skin([circle(8.2, 0), circle(9.6, NotebookBase.feet + 0.3)], floor: true)
                feet.append(foot.placed(x * (shell.width / 2 - 26.5), 0, z * (shell.depth / 2 - 26.5)))
            }
        }
        guard let joined = await Meshes.join(feet, in: root) else { return }
        joined.paint(Materials.darkPlastic)
        root.addChild(joined)
    }
}
