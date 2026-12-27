import RealityKit
import SwiftUI
import WaftCore

/// A part that shows a temperature and can be selected.
@MainActor
final class PartNode {
    let id: String
    let label: String
    let group: SensorGroup?
    let fan: Int?
    let entity: Entity
    /// Where the label points, and what the pointer can hit. In stage metres.
    let bounds: BoundingBox
    private let base: SIMD3<Double>
    private let metallic: Float
    private let roughness: Float
    private var shown: (temperature: Double?, selected: Bool)?

    init(id: String, label: String, group: SensorGroup?, fan: Int? = nil, entity: Entity, bounds: BoundingBox,
         base: SIMD3<Double>, metallic: Float = 0, roughness: Float = 0.5) {
        self.id = id
        self.label = label
        self.group = group
        self.fan = fan
        self.entity = entity
        self.bounds = bounds
        self.base = base
        self.metallic = metallic
        self.roughness = roughness
        tint(nil, selected: false)
    }

    var anchor: SIMD3<Float> { [bounds.center.x, bounds.max.y, bounds.center.z] }

    func tint(_ temperature: Double?, selected: Bool) {
        // Repainting is cheap but not free, so skip changes too small to see.
        if let shown, shown.selected == selected {
            switch (shown.temperature, temperature) {
            case (nil, nil): return
            case let (old?, new?) where abs(old - new) < 0.4: return
            default: break
            }
        }
        shown = (temperature, selected)
        entity.paint(Materials.heated(base, metallic: metallic, roughness: roughness, temperature: temperature, selected: selected))
    }
}

@MainActor
final class FanNode {
    let index: Int
    let rotor: Entity
    let blur: ModelEntity
    var angle: Float = 0
    init(index: Int, rotor: Entity, blur: ModelEntity) {
        self.index = index
        self.rotor = rotor
        self.blur = blur
    }
}

/// Turns a body file into entities.
@MainActor
final class MacBuilder {
    let body: MacBody
    let finish: Finish
    let chip: String
    let fanCount: Int

    let root = Entity()
    /// The part of the case that lifts away.
    let cover = Entity()
    /// Everything that can only be seen with the case open.
    let insides = Entity()
    private(set) var parts: [PartNode] = []
    private(set) var fans: [FanNode] = []

    private var shell: MacBody.Shell { body.shell }
    private let feet: Float = 1.2

    init(body: MacBody, finish: Finish, chip: String, fanCount: Int) {
        self.body = body
        self.finish = finish
        self.chip = chip
        self.fanCount = fanCount
    }

    func build() async {
        root.addChild(cover)
        root.addChild(insides)
        switch body.kind {
        case .laptop: await buildLaptop()
        case .box: await buildBox()
        case .display: await buildDisplay()
        case .tower: await buildTower()
        }
        await addPorts()
        for part in body.parts { await add(part) }
        addShadow()
    }

    // MARK: - Enclosures

    private func buildLaptop() async {
        let w = shell.width, d = shell.depth, r = shell.cornerRadius
        let lid = shell.lid ?? 4.5
        let base = shell.height - lid - feet
        let metal = Materials.aluminium(finish)
        let whole = Meshes.outline(width: w, depth: d, radius: r)

        // Bottom case: a floor and a rim, so there's room for the insides.
        let hollow = Meshes.outline(width: w - 7, depth: d - 7, radius: max(r - 3.5, 1))
        let floor = await Meshes.raise(hollow, height: 1.2)
        floor.paint(metal)
        root.addChild(floor.placed(0, feet, 0))
        let liner = await Meshes.raise(hollow, height: 0.2)
        liner.paint(Self.liner)
        root.addChild(liner.placed(0, feet + 1.2, 0))
        // Wedge shapes keep their full height at the back and lose it towards the front.
        let front = shell.frontHeight ?? base
        let slope = (base - front) / d
        func remaining(_ full: Float) -> ((Float) -> Float)? {
            shell.frontHeight == nil ? nil : { z in max((full - slope * (z + d / 2)) / full, 0.05) }
        }
        // The sides roll under towards the desk.
        let rim = await Meshes.raise(whole.subtracting(hollow), height: base - 1.8, chamfer: 1.6, bottomOnly: true, taper: remaining(base - 1.8))
        rim.paint(metal)
        root.addChild(rim.placed(0, feet, 0))
        // The cut edge under the top case. Matte, so it doesn't glare when seen from above.
        let edge = await Meshes.raise(whole.subtracting(hollow), height: 0.15, chamfer: 0)
        edge.paint(Self.edge)
        let deckTilt = simd_quatf(angle: atan(slope), axis: [1, 0, 0])
        func onDeck(_ entity: Entity, in parent: Entity) {
            // Tip the deck forwards around its back edge.
            let pivot = Entity().placed(0, feet + base - 1.8, -d / 2)
            pivot.orientation = deckTilt
            pivot.addChild(entity)
            entity.position.y -= pivot.position.y
            entity.position.z -= pivot.position.z
            parent.addChild(pivot)
        }
        onDeck(edge.placed(0, feet + base - 1.8, 0), in: insides)
        for x in [-1, 1] as [Float] {
            for z in [-1, 1] as [Float] {
                let foot = ModelEntity(mesh: .generateCylinder(height: feet * Meshes.mm, radius: 8 * Meshes.mm), materials: [Materials.darkPlastic])
                root.addChild(foot.placed(x * (w / 2 - 26), feet / 2, z * (d / 2 - 26)))
            }
        }

        // Top case with real cut-outs for the keyboard and trackpad.
        let top = feet + base - 1.8
        let pad = shell.trackpad ?? [130, 80]
        // Smaller notebooks have slightly shorter keys, to leave room for the trackpad.
        let squeeze: Float = d < 220 ? 0.92 : 1
        let keyboard = CGSize(width: 279, height: CGFloat(114 * squeeze))
        let keyboardGap = min(shell.height > 14 ? 24 : 18, d - Float(keyboard.height) - pad[1] - 13)
        let keyboardZ = -d / 2 + keyboardGap + Float(keyboard.height) / 2
        let padZ = min(d / 2 - 5 - pad[1] / 2, d / 2 - pad[1] / 2 - 4)
        let well = Meshes.outline(width: Float(keyboard.width) + 5, depth: Float(keyboard.height) + 5, radius: 4)
            .offsetBy(dx: 0, dy: CGFloat(keyboardZ))
        let padHole = Meshes.outline(width: pad[0], depth: pad[1], radius: 5).offsetBy(dx: 0, dy: CGFloat(padZ))
        let deck = await Meshes.raise(whole.subtracting(well).subtracting(padHole), height: 1.8, chamfer: 0.5, topOnly: true)
        deck.paint(metal)
        onDeck(deck.placed(0, top, 0), in: cover)

        let light = shell.lightKeyboard == true
        let wellFloor = await Meshes.raise(well, height: shell.blackWell == true ? 0.6 : 1.55)
        // Without the black tray, each key sits in its own hole in the aluminium.
        wellFloor.paint(shell.blackWell == true ? Materials.opening : metal)
        onDeck(wellFloor.placed(0, top + 0.1, 0), in: cover)
        let keys = await Meshes.raise(
            Self.keyboardPath(functionRow: shell.functionRow ?? .full)
                .applying(CGAffineTransform(scaleX: 1, y: CGFloat(squeeze)))
                .offsetBy(dx: 0, dy: CGFloat(keyboardZ)),
            height: 1.0, chamfer: 0.25, segments: 2)
        keys.paint(light ? Materials.surface([0.82, 0.82, 0.82], roughness: 0.6) : Materials.keys)
        onDeck(keys.placed(0, top + 0.7, 0), in: cover)
        // Touch ID, the last key in the top row.
        let sensor = CGRect(x: 6.25 * 19.05 + 9.5 - 6, y: 0, width: 12, height: 12)
        let ringZ = CGFloat(keyboardZ) + (Self.firstRow(shell.functionRow ?? .full) - 6) * CGFloat(squeeze)
        if shell.functionRow != .half {
            let ring = await Meshes.raise(Path(ellipseIn: sensor).subtracting(Path(ellipseIn: sensor.insetBy(dx: 0.45, dy: 0.45))).offsetBy(dx: 0, dy: ringZ), height: 0.08)
            ring.paint(Materials.surface([0.2, 0.2, 0.21], roughness: 0.4))
            onDeck(ring.placed(0, top + 1.68, 0), in: cover)
        }

        let trackpad = await Meshes.slab(width: pad[0] - 0.7, depth: pad[1] - 0.7, height: 1.5, radius: 4.7, chamfer: 0.2)
        trackpad.paint(Materials.surface([finish.red, finish.green, finish.blue], metallic: 0.55, roughness: 0.34))
        onDeck(trackpad.placed(0, top + 0.2, padZ), in: cover)

        if shell.speakerGrilles == true, let holes = Textures.holes(width: 20, height: 112, pitch: 1.5, radius: 0.42) {
            for side in [-1, 1] as [Float] {
                let grille = ModelEntity(mesh: .generatePlane(width: 20 * Meshes.mm, depth: 112 * Meshes.mm), materials: [Self.decal(holes, opacity: 0.85)])
                let gap = (w / 2 - Float(keyboard.width) / 2) / 2 + Float(keyboard.width) / 2 + 0.5
                cover.addChild(grille.placed(side * gap, top + 1.86, keyboardZ))
            }
        }

        // Lid, open at a comfortable angle.
        let hinge = Entity().placed(0, feet + base + 0.4, -d / 2 + 5)
        hinge.orientation = simd_quatf(angle: -112 * .pi / 180, axis: [1, 0, 0])
        cover.addChild(hinge)
        let lidDepth = d - 6
        let back = await Meshes.slab(width: w, depth: lidDepth, height: lid - 0.8, radius: r, chamfer: 1.1)
        back.paint(metal)
        hinge.addChild(back.placed(0, 0.7, lidDepth / 2))
        let bezel = await Meshes.slab(width: w - 1.6, depth: lidDepth - 1.6, height: 0.9, radius: r - 0.8, chamfer: 0.3)
        bezel.paint(Materials.glass)
        hinge.addChild(bezel.placed(0, 0, lidDepth / 2))
        // Even borders at the sides and top, and whatever is left at the bottom.
        let screen = shell.screen ?? [w - 22, lidDepth - 28]
        let border = (w - screen[0]) / 2
        // Only the newest screens are rounded at the bottom too.
        addScreen(width: screen[0], height: screen[1], top: shell.cutout == nil ? 0.5 : 7, bottom: shell.cutout == .island ? 7 : 0, to: hinge) {
            $0.orientation = simd_quatf(angle: .pi, axis: [1, 0, 0])
            _ = $0.placed(0, -0.06, lidDepth - border - screen[1] / 2)
        }
        // The hinge cover: a dark barrel tucked between the lid and the case.
        let bar = ModelEntity(mesh: .generateCylinder(height: (w - 44) * Meshes.mm, radius: 2.7 * Meshes.mm), materials: [Materials.hinge])
        bar.orientation = simd_quatf(angle: .pi / 2, axis: [0, 0, 1])
        root.addChild(bar.placed(0, feet + base - 1.4, -d / 2 + 3.6))
    }

    private func buildBox() async {
        let w = shell.width, d = shell.depth, h = shell.height, r = shell.cornerRadius
        let metal = Materials.aluminium(finish)
        let outer = Meshes.outline(width: w, depth: d, radius: r)
        // Every desktop box stands on a round base, and breathes through or around it.
        let lift = shell.foot ?? 3
        let foot = ModelEntity(mesh: .generateCylinder(height: lift * Meshes.mm, radius: w * 0.43 * Meshes.mm),
                               materials: [lift > 6 ? Materials.surface([0.52, 0.52, 0.53], metallic: 0.8, roughness: 0.5) : Materials.darkPlastic])
        root.addChild(foot.placed(0, lift / 2, 0))
        // The Mac Studio's perforated ring, where cool air goes in.
        if lift > 6, let holes = Textures.holes(width: 40, height: lift - 1, pitch: 2.1, radius: 0.72),
           let ring = Meshes.band(radius: w * 0.43 + 0.3, height: lift - 1, repeating: 40) {
            root.addChild(ModelEntity(mesh: ring, materials: [Self.decal(holes, repeats: true)]).placed(0, 0.5, 0))
        }
        insides.position.y = (lift - 3) * Meshes.mm
        let plate = await Meshes.raise(outer, height: 2, chamfer: 0.6)
        plate.paint(metal)
        root.addChild(plate.placed(0, lift, 0))
        let inner = Meshes.outline(width: w - 7, depth: d - 7, radius: max(r - 3.5, 1))
        let walls = await Meshes.raise(outer.subtracting(inner), height: h - lift - 6)
        walls.paint(metal)
        cover.addChild(walls.placed(0, lift + 2, 0))
        let liner = await Meshes.raise(inner, height: 0.3)
        liner.paint(Self.liner)
        root.addChild(liner.placed(0, lift + 2, 0))
        let edge = await Meshes.raise(outer.subtracting(inner), height: 0.15)
        edge.paint(Self.edge)
        insides.addChild(edge.placed(0, 5, 0))
        let top = await Meshes.raise(outer, height: 5, chamfer: 2.4, topOnly: true)
        top.paint(metal)
        cover.addChild(top.placed(0, h - 5, 0))
        if h > 80, let holes = Textures.holes(width: w - 24, height: h * 0.42, pitch: 3.6, radius: 1.25) {
            // The Mac Studio's rear exhaust.
            let grille = ModelEntity(mesh: .generatePlane(width: (w - 24) * Meshes.mm, height: h * 0.42 * Meshes.mm), materials: [Self.decal(holes)])
            grille.orientation = simd_quatf(angle: .pi, axis: [0, 1, 0])
            cover.addChild(grille.placed(0, h * 0.66, -d / 2 - 0.08))
        }
    }

    private func buildDisplay() async {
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
        let outer = Meshes.outline(width: w, depth: panelHeight, radius: shell.cornerRadius)
        let inner = Meshes.outline(width: w - 6, depth: panelHeight - 6, radius: shell.cornerRadius - 3)
        let frame = await Meshes.raise(outer.subtracting(inner), height: thickness - 3)
        frame.paint(metal)
        root.addChild(upright(frame, y: middle, z: -thickness / 2 + 1.5))
        let glass = await Meshes.raise(outer, height: 1.5, chamfer: 0.4)
        glass.paint(Materials.surface([0.93, 0.93, 0.93], roughness: 0.2))
        root.addChild(upright(glass, y: middle, z: thickness / 2 - 1.5))
        let liner = await Meshes.raise(inner, height: 0.3)
        liner.paint(Self.liner)
        insides.addChild(upright(liner, y: middle, z: thickness / 2 - 1.9))
        let light = SIMD3(finish.red, finish.green, finish.blue) * 0.55 + SIMD3(repeating: 0.42)
        let chinPlate = await Meshes.raise(
            outer.intersection(Path(CGRect(x: CGFloat(-w / 2), y: CGFloat(panelHeight / 2 - chin), width: CGFloat(w), height: CGFloat(chin)))),
            height: 0.4)
        chinPlate.paint(Materials.surface(light, roughness: 0.25))
        // Outline y grows downwards once the panel is upright.
        root.addChild(upright(chinPlate, y: middle, z: thickness / 2 - 0.1))
        addScreen(width: w - 26, height: panelHeight - chin - 26, top: 1, bottom: 1, to: root) {
            $0.orientation = simd_quatf(angle: .pi / 2, axis: [1, 0, 0])
            _ = $0.placed(0, bottom + chin + (panelHeight - chin) / 2, thickness / 2 + 0.12)
        }
        let camera = ModelEntity(mesh: .generateSphere(radius: 1.6 * Meshes.mm), materials: [Materials.opening])
        camera.scale.z = 0.1
        root.addChild(camera.placed(0, shell.height - 6.5, thickness / 2 + 0.05))
        let back = await Meshes.raise(outer, height: 1.5, chamfer: 0.5)
        back.paint(metal)
        cover.addChild(upright(back, y: middle, z: -thickness / 2))

        let foot = await Meshes.slab(width: 130, depth: shell.depth, height: 4, radius: 5, chamfer: 0.8)
        foot.paint(metal)
        root.addChild(foot.placed(0, 0, 0))
        let neck = await Meshes.slab(width: 130, depth: 4, height: bottom + 82, radius: 1.6, chamfer: 0.4)
        neck.paint(metal)
        let lean = Entity().placed(0, 3, -shell.depth / 2 + 4)
        lean.orientation = simd_quatf(angle: 0.24, axis: [1, 0, 0])
        lean.addChild(neck)
        cover.addChild(lean)
    }

    private func buildTower() async {
        let w = shell.width, d = shell.depth, h = shell.height, r = shell.cornerRadius
        let metal = Materials.aluminium(finish)
        let steel = Materials.surface([0.80, 0.80, 0.81], metallic: 1, roughness: 0.2)
        let lift: Float = 26, handles: Float = 32
        let caseHeight = h - lift - handles
        let outer = Meshes.outline(width: w, depth: d, radius: r)
        let floor = await Meshes.raise(outer, height: 5, chamfer: 1)
        floor.paint(metal)
        root.addChild(floor.placed(0, lift, 0))
        let inner = Meshes.outline(width: w - 6, depth: d - 6, radius: r - 3)
        let walls = await Meshes.raise(outer.subtracting(inner), height: caseHeight - 10)
        walls.paint(metal)
        cover.addChild(walls.placed(0, lift + 5, 0))
        let liner = await Meshes.raise(inner, height: 0.3)
        liner.paint(Self.liner)
        insides.addChild(liner.placed(0, lift + 5, 0))
        let top = await Meshes.raise(outer, height: 5, chamfer: 1.4)
        top.paint(metal)
        cover.addChild(top.placed(0, lift + caseHeight - 5, 0))
        if let holes = Textures.holes(width: w - 24, height: caseHeight - 30, pitch: 21, radius: 9) {
            for (z, turn) in [(d / 2 + 0.1, Float(0)), (-d / 2 - 0.1, .pi)] {
                let lattice = ModelEntity(mesh: .generatePlane(width: (w - 24) * Meshes.mm, height: (caseHeight - 30) * Meshes.mm), materials: [Self.decal(holes)])
                lattice.orientation = simd_quatf(angle: turn, axis: [0, 1, 0])
                cover.addChild(lattice.placed(0, lift + caseHeight / 2, z))
            }
        }
        // The stainless steel frame: four posts that become feet and handles.
        for x in [-1, 1] as [Float] {
            for z in [-1, 1] as [Float] {
                let post = ModelEntity(mesh: .generateCylinder(height: (h - 8) * Meshes.mm, radius: 8 * Meshes.mm), materials: [steel])
                root.addChild(post.placed(x * (w / 2 - 20), (h - 8) / 2, z * (d / 2 - 58)))
            }
            let handle = ModelEntity(mesh: .generateBox(width: 16 * Meshes.mm, height: 14 * Meshes.mm, depth: (d - 100) * Meshes.mm, cornerRadius: 7 * Meshes.mm), materials: [steel])
            root.addChild(handle.placed(x * (w / 2 - 20), h - 7, 0))
        }
    }

    private func addScreen(width: Float, height: Float, top: Float, bottom: Float, to parent: Entity, place: (ModelEntity) -> Void) {
        guard let texture = Textures.screen(width: width, height: height, top: top, bottom: bottom, cutout: shell.cutout) else { return }
        var material = UnlitMaterial(applyPostProcessToneMap: false)
        material.color = .init(tint: .white, texture: .init(texture))
        let screen = ModelEntity(mesh: .generatePlane(width: width * Meshes.mm, depth: height * Meshes.mm), materials: [material])
        place(screen)
        parent.addChild(screen)
    }

    static func decal(_ texture: TextureResource, opacity: Float = 1, repeats: Bool = false) -> UnlitMaterial {
        var material = UnlitMaterial()
        // Clamped so edges never show the opposite side, and sharp at shallow angles.
        let sampler = MTLSamplerDescriptor()
        sampler.minFilter = .linear
        sampler.magFilter = .linear
        sampler.mipFilter = .linear
        sampler.maxAnisotropy = 8
        if repeats { sampler.sAddressMode = .repeat }
        material.color = .init(tint: .white, texture: .init(texture, sampler: .init(sampler)))
        material.blending = .transparent(opacity: .init(floatLiteral: opacity))
        // Otherwise one see-through layer hides whatever is drawn behind it next.
        material.writesDepth = false
        return material
    }

    private func addPorts() async {
        for port in body.ports {
            let outline = Meshes.outline(width: port.width, depth: port.height, radius: min(port.height, port.width) * 0.3)
            let opening = await Meshes.raise(outline, height: 0.5, segments: 3)
            opening.paint(Materials.opening)
            // Lying flat, an opening faces up. Tip it forwards, then turn it to its side of the case.
            let turn: Float = switch port.side {
            case .front: 0
            case .right: .pi / 2
            case .back: .pi
            case .left: -.pi / 2
            }
            opening.orientation = simd_quatf(angle: turn, axis: [0, 1, 0]) * simd_quatf(angle: .pi / 2, axis: [1, 0, 0])
            let halfWidth = shell.width / 2 - 0.37, halfDepth = shell.depth / 2 - 0.37
            switch port.side {
            case .left: _ = opening.placed(-halfWidth, port.y, port.at)
            case .right: _ = opening.placed(halfWidth, port.y, port.at)
            case .front: _ = opening.placed(port.at, port.y, halfDepth)
            case .back: _ = opening.placed(port.at, port.y, -halfDepth)
            }
            // Box and tower ports are cut into the part that lifts away.
            (body.kind == .laptop ? root : cover).addChild(opening)
        }
    }

    private func addShadow() {
        guard let texture = Textures.shadow else { return }
        let plane = ModelEntity(
            mesh: .generatePlane(width: shell.width * 1.5 * Meshes.mm, depth: max(shell.depth, shell.width * 0.4) * 1.6 * Meshes.mm),
            materials: [Self.decal(texture, opacity: 0.55)])
        root.addChild(plane.placed(0, -0.3, 0))
    }

    /// The inside of the case, darker than the outside so the parts stand out.
    private static let edge = Materials.surface([0.44, 0.44, 0.46], roughness: 0.8)
    private static let liner = Materials.surface([0.21, 0.215, 0.225], metallic: 0.4, roughness: 0.6)

    /// A standard notebook keyboard, as one outline.
    /// Where the middle of the top row is, from the middle of the keyboard.
    static func firstRow(_ row: MacBody.FunctionRow) -> CGFloat { -(5 + rowHeight(row)) * 19.05 / 2 + rowHeight(row) * 19.05 / 2 }
    private static func rowHeight(_ row: MacBody.FunctionRow) -> CGFloat { row == .full ? 1 : 0.62 }

    static func keyboardPath(functionRow: MacBody.FunctionRow) -> Path {
        let unit: CGFloat = 19.05, gap: CGFloat = 2.7
        let topRow: [CGFloat] = switch functionRow {
        case .full: [1.5] + Array(repeating: 1, count: 13)
        case .half: Array(repeating: 14.5 / 14, count: 14)
        case .touchBar: [1, 12.3, 1.2]
        }
        let rows: [(height: CGFloat, keys: [CGFloat])] = [
            (rowHeight(functionRow), topRow),
            (1, Array(repeating: 1, count: 13) + [1.5]),
            (1, [1.5] + Array(repeating: 1, count: 13)),
            (1, [1.75] + Array(repeating: 1, count: 11) + [1.75]),
            (1, [2.25] + Array(repeating: 1, count: 10) + [2.25]),
            (1, [1, 1, 1, 1.25, 5, 1.25, 1]),
        ]
        var path = Path()
        var y = -rows.reduce(0) { $0 + $1.height } * unit / 2
        func key(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) {
            path.addRoundedRect(in: CGRect(x: x + gap / 2, y: y + gap / 2, width: width - gap, height: height - gap),
                                cornerSize: CGSize(width: 2, height: 2), style: .continuous)
        }
        for (index, row) in rows.enumerated() {
            var x = -14.5 * unit / 2
            for width in row.keys {
                key(x, y, width * unit, row.height * unit)
                x += width * unit
            }
            if index == rows.count - 1 {
                let half = unit / 2
                key(x, y + half, unit, half)
                key(x + unit, y, unit, half)
                key(x + unit, y + half, unit, half)
                key(x + unit * 2, y + half, unit, half)
            }
            y += row.height * unit
        }
        return path
    }

    // MARK: - Insides

    private func add(_ part: MacBody.Part) async {
        guard part.at.count == 3, part.size.count == 3 else { return }
        let holder = Entity().placed(part.at[0], part.at[1], part.at[2])
        holder.orientation = simd_quatf(angle: (part.roll ?? 0) * .pi / 180, axis: [0, 0, 1])
            * simd_quatf(angle: (part.tilt ?? 0) * .pi / 180, axis: [1, 0, 0])
        insides.addChild(holder)
        let w = part.size[0], h = part.size[1], d = part.size[2]

        func bounds(_ x: Float, _ z: Float, _ width: Float, _ depth: Float, _ height: Float? = nil) -> BoundingBox {
            // Work out the box in stage space, allowing for parts that stand upright.
            let half = SIMD3(width / 2, (height ?? h) / 2, depth / 2) * Meshes.mm
            let center = SIMD3(x, (height ?? h) / 2, z) * Meshes.mm
            var box = BoundingBox()
            for corner in 0..<8 {
                let sign = SIMD3<Float>(corner & 1 == 0 ? -1 : 1, corner & 2 == 0 ? -1 : 1, corner & 4 == 0 ? -1 : 1)
                box = box.union(holder.convert(position: center + half * sign, to: root))
            }
            return box
        }
        func node(_ entity: Entity, base: SIMD3<Double>, metallic: Float = 0, roughness: Float = 0.5) {
            parts.append(PartNode(id: part.id, label: part.label ?? "", group: part.group, fan: part.fan, entity: entity,
                                  bounds: bounds(0, 0, w, d), base: base, metallic: metallic, roughness: roughness))
        }

        switch part.kind {
        case .board:
            var outline = Path()
            for (index, point) in (part.path ?? []).enumerated() where point.count == 2 {
                let place = CGPoint(x: CGFloat(point[0]), y: CGFloat(point[1]))
                if index == 0 { outline.move(to: place) } else { outline.addLine(to: place) }
            }
            if part.path == nil {
                // Follow the case's round corners in a desktop Mac.
                let radius = body.kind == .box ? max(shell.cornerRadius - (shell.width - w) / 2, 3) : 3
                outline = Meshes.outline(width: w, depth: d, radius: radius)
            } else { outline.closeSubpath() }
            // Leave room for the fans.
            for fan in body.parts where (fan.kind == .fan || fan.kind == .blower) && fan.tilt == part.tilt && fan.roll == part.roll {
                let radius = CGFloat(fan.size[0] / 2 + 3)
                let place = Self.position(of: fan, on: part)
                outline = outline.subtracting(Path(ellipseIn: CGRect(x: place.x - radius, y: place.y - radius, width: radius * 2, height: radius * 2)))
            }
            let board = await Meshes.raise(outline, height: h)
            board.paint(Materials.circuit)
            holder.addChild(board)
            await addComponents(on: outline, board: part, to: holder)

        case .chip:
            await addChip(part, to: holder, bounds: bounds)

        case .pipe:
            var line = Path()
            for (index, point) in (part.path ?? []).enumerated() where point.count == 2 {
                let place = CGPoint(x: CGFloat(point[0]), y: CGFloat(point[1]))
                if index == 0 { line.move(to: place) } else { line.addLine(to: place) }
            }
            let stroke = line.strokedPath(StrokeStyle(lineWidth: CGFloat(d), lineCap: .round, lineJoin: .round))
            let pipe = await Meshes.raise(stroke, height: h, chamfer: h * 0.4)
            holder.addChild(pipe)
            parts.append(PartNode(id: part.id, label: "", group: part.group, entity: pipe, bounds: BoundingBox(),
                                  base: [0.80, 0.47, 0.32], metallic: 1, roughness: 0.34))

        case .fins:
            var strips = Path()
            var x = -w / 2
            while x < w / 2 {
                strips.addRect(CGRect(x: CGFloat(x), y: CGFloat(-d / 2), width: 0.7, height: CGFloat(d)))
                x += 2.1
            }
            let fins = await Meshes.raise(strips, height: h)
            holder.addChild(fins)
            parts.append(PartNode(id: part.id, label: "", group: part.group, entity: fins, bounds: BoundingBox(),
                                  base: [0.80, 0.52, 0.38], metallic: 1, roughness: 0.35))

        case .heatsink:
            let base = await Meshes.slab(width: w, depth: d, height: h * 0.18, radius: 3)
            base.paint(Materials.copper)
            holder.addChild(base)
            var strips = Path()
            var x = -w / 2 + 1
            while x < w / 2 - 1 {
                strips.addRect(CGRect(x: CGFloat(x), y: CGFloat(-d / 2), width: 0.9, height: CGFloat(d)))
                x += 3.2
            }
            let fins = await Meshes.raise(strips, height: h * 0.82)
            holder.addChild(fins.placed(0, h * 0.18, 0))
            node(fins, base: [0.72, 0.73, 0.74], metallic: 0.9, roughness: 0.4)

        case .fan, .blower:
            await addFan(part, to: holder, bounds: bounds(0, 0, w, w))

        case .battery:
            let cell = await Meshes.slab(width: w, depth: d, height: h, radius: 3.5, chamfer: 1)
            holder.addChild(cell)
            node(cell, base: [0.075, 0.075, 0.08], roughness: 0.48)

        case .storage:
            let count = max(1, Int(max(w, d) / 16))
            let group = Entity()
            for index in 0..<count {
                let offset = (Float(index) - Float(count - 1) / 2) * max(w, d) / Float(count)
                let chip = await Meshes.slab(width: w > d ? w / Float(count) - 2 : w, depth: w > d ? d : d / Float(count) - 2, height: h, radius: 0.6, chamfer: 0.15)
                group.addChild(w > d ? chip.placed(offset, 0, 0) : chip.placed(0, 0, offset))
            }
            holder.addChild(group)
            node(group, base: [0.07, 0.075, 0.08], roughness: 0.4)

        case .speaker, .power:
            let block = await Meshes.slab(width: w, depth: d, height: h, radius: min(w, d) * 0.12, chamfer: 0.8)
            holder.addChild(block)
            block.paint(Materials.darkPlastic)
            if part.label != nil { node(block, base: [0.055, 0.055, 0.06], roughness: 0.6) }

        case .spreader:
            let plate = await Meshes.slab(width: w, depth: d, height: h, radius: 5, chamfer: 0.2)
            holder.addChild(plate)
            parts.append(PartNode(id: part.id, label: "", group: part.group, entity: plate, bounds: BoundingBox(),
                                  base: [0.62, 0.62, 0.64], metallic: 0.8, roughness: 0.42))
        }
    }

    /// Where a part sits on a board, in the board's own flat coordinates.
    private static func position(of part: MacBody.Part, on board: MacBody.Part) -> CGPoint {
        let offset = SIMD3(part.at[0] - board.at[0], part.at[1] - board.at[1], part.at[2] - board.at[2])
        if let roll = board.roll { return CGPoint(x: CGFloat(roll > 0 ? offset.y : -offset.y), y: CGFloat(offset.z)) }
        if let tilt = board.tilt { return CGPoint(x: CGFloat(offset.x), y: CGFloat(tilt > 0 ? -offset.y : offset.y)) }
        return CGPoint(x: CGFloat(offset.x), y: CGFloat(offset.z))
    }

    /// Small packages scattered over a board, so it reads as electronics.
    private func addComponents(on outline: Path, board: MacBody.Part, to holder: Entity) async {
        let height = board.size[1]
        let box = outline.boundingRect
        var random = SplitMix(state: 7)
        var chips = Path(), passives = Path()
        let reserved = body.parts.filter { ![.board, .pipe, .speaker].contains($0.kind) }.map { part in
            let place = Self.position(of: part, on: board)
            return CGRect(x: place.x - CGFloat(part.size[0] / 2 + 2), y: place.y - CGFloat(part.size[2] / 2 + 2),
                          width: CGFloat(part.size[0] + 4), height: CGFloat(part.size[2] + 4))
        }
        for _ in 0..<260 {
            let x = CGFloat(random.next(in: Float(box.minX)...Float(box.maxX)))
            let y = CGFloat(random.next(in: Float(box.minY)...Float(box.maxY)))
            let isChip = random.next(in: 0...1) > 0.8
            let size = isChip ? CGFloat(random.next(in: 4...8)) : CGFloat(random.next(in: 1...2.2))
            let rect = CGRect(x: x, y: y, width: size, height: isChip ? size * 0.8 : size * 0.6)
            let corners = [CGPoint(x: rect.minX - 1, y: rect.minY - 1), CGPoint(x: rect.maxX + 1, y: rect.minY - 1),
                           CGPoint(x: rect.minX - 1, y: rect.maxY + 1), CGPoint(x: rect.maxX + 1, y: rect.maxY + 1)]
            guard corners.allSatisfy({ outline.contains($0, eoFill: false) }), !reserved.contains(where: { $0.intersects(rect) }) else { continue }
            if isChip { chips.addRect(rect) } else { passives.addRect(rect) }
        }
        if !chips.isEmpty {
            let entity = await Meshes.raise(chips, height: 0.9)
            entity.paint(Materials.chipPackage)
            holder.addChild(entity.placed(0, height, 0))
        }
        if !passives.isEmpty {
            let entity = await Meshes.raise(passives, height: 0.6)
            entity.paint(Materials.surface([0.42, 0.38, 0.32], metallic: 0.3, roughness: 0.5))
            holder.addChild(entity.placed(0, height, 0))
        }
    }

    /// The chip package: one die split into CPU and GPU areas, with memory beside it.
    private func addChip(_ part: MacBody.Part, to holder: Entity, bounds: (Float, Float, Float, Float, Float?) -> BoundingBox) async {
        let w = part.size[0], h = part.size[1], d = part.size[2]
        let modules = chip.contains("Ultra") ? 8 : chip.contains("Max") ? 4 : 2
        let substrate = await Meshes.slab(width: w, depth: d, height: h * 0.45, radius: 1.5, chamfer: 0.15)
        substrate.paint(Materials.surface([0.10, 0.16, 0.14], roughness: 0.5))
        holder.addChild(substrate)
        let dieWidth = w * 0.52, dieDepth = d * 0.86
        // Apple's larger chips are mostly GPU.
        let cpuShare: Float = chip.contains("Max") || chip.contains("Ultra") ? 0.34 : chip.contains("Pro") ? 0.42 : 0.5
        let areas: [(id: String, label: String, group: SensorGroup, z: Float, depth: Float)] = [
            ("cpu", "CPU", .cpu, -dieDepth / 2 + dieDepth * cpuShare / 2, dieDepth * cpuShare),
            ("gpu", "GPU", .gpu, dieDepth / 2 - dieDepth * (1 - cpuShare) / 2, dieDepth * (1 - cpuShare)),
        ]
        for area in areas {
            let die = await Meshes.slab(width: dieWidth, depth: area.depth - 0.5, height: h * 0.55, radius: 0.5, chamfer: 0.1)
            holder.addChild(die.placed(0, h * 0.45, area.z))
            parts.append(PartNode(id: area.id, label: area.label, group: area.group, entity: die,
                                  bounds: bounds(0, area.z, dieWidth, area.depth, nil),
                                  base: [0.30, 0.31, 0.33], metallic: 0.6, roughness: 0.25))
        }
        let memory = Entity()
        let perSide = modules / 2
        for index in 0..<modules {
            let side: Float = index < perSide ? -1 : 1
            let slot = Float(index % perSide)
            let depth = dieDepth / Float(perSide)
            let module = await Meshes.slab(width: w * 0.17, depth: depth - 1.4, height: h * 0.4, radius: 0.5, chamfer: 0.1)
            memory.addChild(module.placed(side * w * 0.375, h * 0.45, -dieDepth / 2 + depth * (slot + 0.5)))
        }
        holder.addChild(memory)
        parts.append(PartNode(id: "memory", label: "Memory", group: .memory, entity: memory,
                              bounds: bounds(w * 0.375, 0, w * 0.17, dieDepth, nil), base: [0.055, 0.055, 0.06], roughness: 0.35))
    }

    static let blades = 13

    private func addFan(_ part: MacBody.Part, to holder: Entity, bounds: BoundingBox) async {
        let index = part.fan ?? 0
        // The body file describes the fullest layout; the Mac knows how many it really has.
        guard index < fanCount else { return }
        let diameter = part.size[0], h = part.size[1], radius = diameter / 2
        let ring = Path(ellipseIn: CGRect(x: CGFloat(-radius), y: CGFloat(-radius), width: CGFloat(diameter), height: CGFloat(diameter)))
        let hole = Path(ellipseIn: CGRect(x: CGFloat(-radius + 1.6), y: CGFloat(-radius + 1.6), width: CGFloat(diameter - 3.2), height: CGFloat(diameter - 3.2)))
        let wall = await Meshes.raise(ring.subtracting(hole), height: h, segments: 24)
        wall.paint(Materials.surface([0.16, 0.165, 0.175], metallic: 0.5, roughness: 0.45))
        holder.addChild(wall)
        let floor = await Meshes.raise(ring, height: 0.5, segments: 24)
        floor.paint(Materials.darkPlastic)
        holder.addChild(floor)

        let rotor = Entity().placed(0, 0.7, 0)
        let hub = ModelEntity(mesh: .generateCylinder(height: (h - 1) * Meshes.mm, radius: radius * 0.34 * Meshes.mm),
                              materials: [Materials.surface([0.10, 0.10, 0.11], metallic: 0.3, roughness: 0.35)])
        rotor.addChild(hub.placed(0, (h - 1) / 2, 0))
        if let mesh = Meshes.impeller(radius: radius - 2.6, hub: radius * 0.34, height: h - 1.6, blades: Self.blades) {
            rotor.addChild(ModelEntity(mesh: mesh, materials: [Materials.surface([0.34, 0.35, 0.37], metallic: 0.5, roughness: 0.38)]))
        }
        holder.addChild(rotor)
        let blur = ModelEntity(mesh: .generateCylinder(height: 0.2 * Meshes.mm, radius: (radius - 2.6) * Meshes.mm), materials: [])
        holder.addChild(blur.placed(0, h - 0.6, 0))
        fans.append(FanNode(index: index, rotor: rotor, blur: blur))
        parts.append(PartNode(id: part.id, label: part.label ?? "Fan", group: nil, fan: index, entity: Entity(), bounds: bounds, base: .zero))
    }
}
