import RealityKit
import SwiftUI

/// The cases of Macs that stay on a desk.
extension MacBuilder {
    // MARK: - Mac mini and Mac Studio

    func buildBox() {
        let w = shell.width, d = shell.depth, h = shell.height, r = shell.cornerRadius
        let metal = Materials.aluminium(finish)
        let lift = shell.foot ?? 3, opensBelow = body.cover == .bottom
        let outer = Meshes.outline(width: w, depth: d, radius: r)
        let inner = Meshes.outline(width: w - 7, depth: d - 7, radius: max(r - 3.5, 1))
        outline.core = Meshes.prism(width: w, depth: d, radius: r, from: 0, to: h)
        addBase(lift)

        // A Mac that opens at the bottom turns to glass all over. One that opens at the top keeps its floor.
        let isSlatted = shell.base == .slatted
        let floor = isSlatted ? Meshes.raise(inner, height: 0.8) : Meshes.raise(outer, height: 2, chamfer: 0.6)
        floor.paint(isSlatted ? Materials.darkPlastic : metal)
        floor.name = Seen.glass
        (opensBelow ? cover : root).addChild(floor.placed(0, isSlatted ? lift + 1.2 : lift, 0))
        let wallBase = isSlatted ? lift : lift + 2
        let walls = Meshes.raise(outer.subtracting(inner), height: h - 4 - wallBase)
        walls.paint(metal)
        walls.name = Seen.glass
        cover.addChild(walls.placed(0, wallBase, 0))
        let top = Meshes.raise(outer, height: 5, chamfer: 2.4, topOnly: true)
        top.paint(metal)
        top.name = Seen.glass
        cover.addChild(top.placed(0, h - 5, 0))

        // A dark inside for the parts to stand out against, on the far side from where you look in.
        let liner = Meshes.raise(inner, height: 0.4, facing: opensBelow ? .down : .up)
        liner.paint(Self.liner)
        insides.addChild(liner.placed(0, opensBelow ? h - 5.2 : lift + 2, 0))
        let edge = Meshes.raise(outer.subtracting(inner), height: 0.15)
        edge.paint(Self.edge)
        insides.addChild(edge.placed(0, opensBelow ? h - 5.2 : lift + 2, 0))

        if let grille = shell.grille, grille.count == 3, let holes = Textures.holes(width: grille[0], height: grille[1], pitch: 1.7, radius: 0.62) {
            let vent = ModelEntity(mesh: .generatePlane(width: grille[0] * Meshes.mm, height: grille[1] * Meshes.mm), materials: [Self.decal(holes)])
            vent.orientation = simd_quatf(angle: .pi, axis: [0, 1, 0])
            vent.name = Seen.solid
            cover.addChild(vent.placed(0, grille[2], -d / 2 - 0.08))
        }
    }

    /// What the case stands on, which is also where it breathes.
    private func addBase(_ lift: Float) {
        let sizes = shell.baseWidth ?? [shell.width * 0.84, shell.width * 0.84]
        let low = sizes[0] / 2, high = sizes[1] / 2
        let parent = body.cover == .bottom ? cover : root
        func disc(_ radius: Float, height: Float, chamfer: Float) -> Entity {
            let disc = Meshes.raise(Path(ellipseIn: CGRect(x: CGFloat(-radius), y: CGFloat(-radius), width: CGFloat(radius * 2), height: CGFloat(radius * 2))),
                                          height: height, chamfer: chamfer, segments: 24)
            disc.name = Seen.glass
            parent.addChild(disc)
            return disc
        }
        func side(_ bottom: Float, _ top: Float, height: Float, at y: Float, repeating: Float, _ material: any RealityKit.Material) {
            guard let mesh = Meshes.band(bottom: bottom, top: top, height: height, repeating: repeating) else { return }
            let band = ModelEntity(mesh: mesh, materials: [material])
            band.name = Seen.solid
            parent.addChild(band.placed(0, y, 0))
        }

        switch shell.base ?? .plain {
        case .plain:
            // Mac mini until 2023: a black cover, with a gap all the way round above it.
            disc(low, height: lift - 0.7, chamfer: 0.9).paint(Materials.darkPlastic)
            side(high - 2.4, high - 2.4, height: 1.4, at: lift - 1, repeating: 40, Materials.opening)
        case .perforated:
            // Mac Studio: a slanted ring of fine holes around a rubber foot.
            disc(low - 1.5, height: 0.8, chamfer: 0.2).paint(Materials.darkPlastic)
            side(low, high, height: lift - 0.5, at: 0.5, repeating: 38, Materials.surface([0.62, 0.62, 0.63], metallic: 0.85, roughness: 0.42))
            let slant = length(SIMD2(high - low, lift - 0.5))
            if let holes = Textures.holes(width: 38, height: slant, pitch: 1.9, radius: 0.64) {
                side(low + 0.1, high + 0.1, height: lift - 0.5, at: 0.45, repeating: 38, Self.decal(holes, repeats: true))
            }
        case .slatted:
            // Mac mini since 2024: slats in the shadow behind the rim of a black foot.
            disc(low, height: 2.6, chamfer: 0.8).paint(Materials.darkPlastic)
            if let slats = Textures.slats(width: 24, height: lift - 0.4, pitch: 2.4) {
                side(high, high, height: lift - 0.4, at: 1.6, repeating: 24, Self.decal(slats, repeats: true))
            }
        }
    }

    // MARK: - iMac

    func buildDisplay() {
        let w = shell.width, thickness = shell.lid ?? 11.5
        let panelHeight = shell.panelHeight ?? 372, chin = shell.chin ?? 58
        let metal = Materials.aluminium(finish)
        let bottom = shell.height - panelHeight
        // Built lying down, then stood up: outline y becomes height.
        func upright(_ entity: Entity, y: Float, z: Float) -> Entity {
            let holder = Entity().placed(0, y, z)
            holder.orientation = simd_quatf(angle: .pi / 2, axis: [1, 0, 0])
            holder.addChild(entity)
            return holder
        }
        let middle = bottom + panelHeight / 2
        // With room for the air that comes and goes underneath.
        outline.core = Meshes.prism(width: w, depth: panelHeight + 30, radius: shell.cornerRadius, from: -thickness / 2, to: thickness / 2)
            .map { [$0.x, (middle - 15) * Meshes.mm - $0.z, $0.y] }
        outline.rest = Meshes.prism(width: 130, depth: shell.depth, radius: 5, from: 0, to: 4)
        let outer = Meshes.outline(width: w, depth: panelHeight, radius: shell.cornerRadius)
        let inner = Meshes.outline(width: w - 6, depth: panelHeight - 6, radius: shell.cornerRadius - 3)
        let frame = Meshes.raise(outer.subtracting(inner), height: thickness - 3)
        frame.paint(metal)
        root.addChild(upright(frame, y: middle, z: -thickness / 2 + 1.5))
        let glass = Meshes.raise(outer, height: 1.5, chamfer: 0.4)
        glass.paint(Materials.surface([0.93, 0.93, 0.93], roughness: 0.2))
        root.addChild(upright(glass, y: middle, z: thickness / 2 - 1.5))
        // Unlike the others, an iMac is bare metal inside.
        let liner = Meshes.raise(inner, height: 0.3)
        liner.paint(Materials.surface([0.74, 0.745, 0.75], metallic: 0.35, roughness: 0.55))
        insides.addChild(upright(liner, y: middle, z: thickness / 2 - 1.9))
        let chinPlate = Meshes.raise(
            outer.intersection(Path(CGRect(x: CGFloat(-w / 2), y: CGFloat(panelHeight / 2 - chin), width: CGFloat(w), height: CGFloat(chin)))),
            height: 0.4)
        chinPlate.paint(Materials.surface(finish.pale, roughness: 0.25))
        // Outline y grows downwards once the panel is upright.
        root.addChild(upright(chinPlate, y: middle, z: thickness / 2 - 0.1))
        let screen = shell.screen ?? [w - 26, panelHeight - chin - 26]
        addScreen(.init(width: screen[0], height: screen[1], top: 1, bottom: 1), to: root) {
            $0.orientation = simd_quatf(angle: .pi / 2, axis: [1, 0, 0])
            _ = $0.placed(0, shell.height - (w - screen[0]) / 2 - screen[1] / 2, thickness / 2 + 0.12)
        }
        let camera = ModelEntity(mesh: .generateSphere(radius: 1.6 * Meshes.mm), materials: [Materials.opening])
        camera.scale.z = 0.1
        root.addChild(camera.placed(0, shell.height - 6.5, thickness / 2 + 0.05))
        let back = Meshes.raise(outer, height: 1.5, chamfer: 0.5)
        back.paint(metal)
        back.name = Seen.glass
        cover.addChild(upright(back, y: middle, z: -thickness / 2))
        if let grille = shell.grille, grille.count == 3, let holes = Textures.holes(width: grille[0], height: grille[1], pitch: 1.7, radius: 0.55) {
            // Along the bottom edge, facing the desk.
            let vent = ModelEntity(mesh: .generatePlane(width: grille[0] * Meshes.mm, depth: grille[1] * Meshes.mm), materials: [Self.decal(holes)])
            vent.orientation = simd_quatf(angle: .pi, axis: [1, 0, 0])
            root.addChild(vent.placed(grille[2], bottom - 0.1, 0))
        }

        let foot = Meshes.slab(width: 130, depth: shell.depth, height: 4, radius: 5, chamfer: 0.8)
        let pale = Materials.surface(finish.pale, metallic: 0.2, roughness: 0.42)
        foot.paint(pale)
        // Otherwise it shines through the fan control.
        foot.name = Seen.glass
        cover.addChild(foot)
        // The power cable goes through a hole in the stand.
        let hole = Path(roundedRect: CGRect(x: -14, y: 86, width: 28, height: 50), cornerRadius: 14)
        let blade = Path(CGRect(x: -65, y: 0, width: 130, height: CGFloat(bottom + 82))).subtracting(hole)
        func standing(_ outline: Path, _ thickness: Float) -> Entity {
            let holder = Entity(), flat = Meshes.raise(outline, height: thickness, chamfer: min(0.4, thickness * 0.4))
            flat.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
            holder.addChild(flat.placed(0, 0, thickness / 2))
            return holder
        }
        let neck = standing(blade, 4)
        neck.paint(metal)
        neck.name = Seen.glass
        let lean = Entity().placed(0, 3, -shell.depth / 2 + 4)
        lean.orientation = simd_quatf(angle: 0.24, axis: [1, 0, 0])
        lean.addChild(neck)
        // Pale from the front, like the chin, and as bold as the back from behind.
        let front = standing(blade.intersection(Path(CGRect(x: -64.5, y: 0.5, width: 129, height: CGFloat(bottom + 81)))), 0.1)
        front.paint(pale)
        front.name = Seen.glass
        lean.addChild(front.placed(0, 0, 2.05))
        cover.addChild(lean)
    }

    // MARK: - Mac Pro

    /// How far the handles stand out above the case.
    static let handles: Float = 55

    func buildTower() {
        let w = shell.width, d = shell.depth, h = shell.height, r = shell.cornerRadius
        let metal = Materials.aluminium(finish)
        let steel = Materials.surface([0.80, 0.80, 0.81], metallic: 1, roughness: 0.18)
        let lift = shell.foot ?? 46.5, top = h - Self.handles, caseHeight = top - lift
        outline.core = Meshes.prism(width: w, depth: d, radius: r, from: 0, to: h)
        let outer = Meshes.outline(width: w, depth: d, radius: r)
        let inner = Meshes.outline(width: w - 6, depth: d - 6, radius: r - 3)
        let floor = Meshes.raise(outer, height: 5, chamfer: 1)
        floor.paint(metal)
        root.addChild(floor.placed(0, lift, 0))
        let walls = Meshes.raise(outer.subtracting(inner), height: caseHeight - 10)
        walls.paint(metal)
        walls.name = Seen.glass
        cover.addChild(walls.placed(0, lift + 5, 0))
        let liner = Meshes.raise(inner, height: 0.3)
        liner.paint(Self.liner)
        insides.addChild(liner.placed(0, lift + 5, 0))
        let lid = Meshes.raise(outer, height: 5, chamfer: 1.4)
        lid.paint(metal)
        lid.name = Seen.glass
        cover.addChild(lid.placed(0, top - 5, 0))
        // The handle you turn to lift the case off lies flat in the lid: a round plate, with a hollow for your fingers in its back half.
        func circle(_ radius: CGFloat) -> Path { Path(ellipseIn: CGRect(x: -radius, y: -radius, width: radius * 2, height: radius * 2)) }
        let back = Path(CGRect(x: -60, y: -60, width: 120, height: 63.7))
        let seam = circle(50).subtracting(circle(49.6)).union(Path(CGRect(x: -49.8, y: 3.5, width: 99.6, height: 0.4)))
        let hollow = Meshes.raise(circle(37).intersection(back), height: 0.5, segments: 20)
        hollow.paint(Materials.surface([0.74, 0.74, 0.75], metallic: 0.9, roughness: 0.6))
        let line = Meshes.raise(seam, height: 0.5, segments: 20)
        line.paint(Materials.opening)
        cover.addChild(hollow.placed(0, top - 0.42, 0))
        cover.addChild(line.placed(0, top - 0.38, 0))

        // The lattice wraps a little way round the corners, front and back.
        let ring = Meshes.ring(width: w + 0.2, depth: d + 0.2, radius: r)
        for front in [true, false] {
            let run = ring.filter { ($0.y > 0) == front && abs($0.x) < w / 2 - 6 && abs($0.y) > d / 2 - r }.sorted { front ? $0.x < $1.x : $0.x > $1.x }
            let width = zip(run, run.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
            // Round the back it stops at the panel with the ports.
            let panel = body.ports.first { $0.plug == .panel && $0.side == (front ? .front : .back) }
            let gap = panel.map { CGRect(x: CGFloat(width / 2 + $0.at - $0.width / 2), y: CGFloat($0.y - $0.height / 2 - lift - 7), width: CGFloat($0.width), height: CGFloat($0.height)) }
            guard let picture = Textures.lattice(width: width, height: caseHeight - 14, gap: gap), let mesh = Meshes.wrap(run, height: caseHeight - 14) else { continue }
            let lattice = ModelEntity(mesh: mesh, materials: [Self.decal(picture)])
            lattice.name = Seen.solid
            cover.addChild(lattice.placed(0, lift + 7, 0))
        }

        // The steel frame: each tube runs up from one foot, over the top as a handle, and down to the other.
        let x = w / 2 - 29, bend: Float = 22, summit = h - 8
        for z in [d / 2 - 29, 29 - d / 2] {
            // Where a handle comes through the lid.
            let slot = Meshes.raise(Meshes.outline(width: 187, depth: 29, radius: 14.5).subtracting(Meshes.outline(width: 183, depth: 25, radius: 12.5)), height: 0.5, segments: 12)
            slot.paint(Materials.surface([0.42, 0.42, 0.43], metallic: 1, roughness: 0.4))
            cover.addChild(slot.placed(0, top - 0.4, z))
            var path: [SIMD3<Float>] = [[-x, 5, z], [-x, summit - bend, z]]
            path += (1...8).map { let a = Float($0) / 8 * .pi / 2; return [-x + bend - bend * cos(a), summit - bend + bend * sin(a), z] }
            path += path.reversed().map { [-$0.x, $0.y, $0.z] }
            let tube = Meshes.tube(path, radius: 8)
            tube.paint(steel)
            root.addChild(tube)
            for side in [-x, x] {
                let foot = Meshes.raise(circle(27.5), height: 7, chamfer: 2, segments: 16)
                foot.paint(steel)
                root.addChild(foot.placed(side, 0, z))
            }
        }
    }
}
