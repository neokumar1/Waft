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
    /// The part of the case that turns to glass.
    let cover = Entity()
    /// The same shapes as smoky glass, with the vents and ports still solid.
    private(set) var glass = Entity()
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
        glass = cover.clone(recursive: true)
        Self.keepGlass(glass)
        glass.isEnabled = false
        root.addChild(glass)
        for part in body.parts { await add(part) }
        await joinFixed()
        addShadow()
    }

    // MARK: - Enclosures

    /// Parts inside that never move or change colour, by what they're made of.
    private var fixed: [Look: [Entity]] = [:]

    private enum Look: Hashable, CaseIterable {
        case circuit, gold, package, coil, shield, speck, ribbon, black, copper, pale, plastic, seam, housing, lip, substrate, driver

        @MainActor var material: PhysicallyBasedMaterial {
            switch self {
            case .circuit: Materials.circuit
            case .gold: Materials.gold
            case .package: Materials.chipPackage
            case .coil: Materials.coil
            case .shield: Materials.shield
            case .speck: Materials.speck
            case .ribbon: Materials.ribbon
            case .black: Materials.black
            case .copper: Materials.copper
            case .pale: Materials.pale
            case .plastic: Materials.darkPlastic
            case .seam: Materials.surface([0.17, 0.17, 0.18], roughness: 0.5)
            case .housing: Materials.surface([0.05, 0.052, 0.056], metallic: 0.25, roughness: 0.5)
            case .lip: Materials.surface([0.22, 0.225, 0.235], metallic: 0.5, roughness: 0.4)
            case .substrate: Materials.surface([0.035, 0.04, 0.042], roughness: 0.45)
            case .driver: Materials.surface([0.24, 0.24, 0.25], metallic: 0.4, roughness: 0.5)
            }
        }

        init(_ tone: MacBody.Part.Tone) {
            self = switch tone {
            case .black: .black
            case .copper: .copper
            case .silver: .shield
            case .pale: .pale
            }
        }
    }

    private func fix(_ entity: Entity, _ look: Look) { fixed[look, default: []].append(entity) }

    private func joinFixed() async {
        for look in Look.allCases {
            guard let entities = fixed[look], let joined = await Meshes.join(entities, in: insides) else { continue }
            joined.paint(look.material)
            insides.addChild(joined)
            entities.forEach { $0.removeFromParent() }
        }
        fixed = [:]
    }

    /// Pieces of the cover that stay in view, by name, when the case turns to glass.
    private enum Seen { static let glass = "glass", faint = "faint glass", solid = "solid" }

    /// Keeps the named pieces of a copy of the cover, and drops everything else.
    private static func keepGlass(_ entity: Entity) {
        for child in Array(entity.children) {
            switch child.name {
            case Seen.glass: child.paint(Materials.smoke)
            case Seen.faint: child.paint(Materials.faintSmoke)
            case Seen.solid: break
            default:
                if child is ModelEntity || child.children.isEmpty { child.removeFromParent() } else { keepGlass(child) }
            }
        }
    }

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
        deck.name = Seen.faint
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
        back.name = Seen.faint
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
        walls.name = Seen.glass
        cover.addChild(walls.placed(0, lift + 2, 0))
        let liner = await Meshes.raise(inner, height: 0.3)
        liner.paint(Self.liner)
        root.addChild(liner.placed(0, lift + 2, 0))
        let edge = await Meshes.raise(outer.subtracting(inner), height: 0.15)
        edge.paint(Self.edge)
        insides.addChild(edge.placed(0, 5, 0))
        let top = await Meshes.raise(outer, height: 5, chamfer: 2.4, topOnly: true)
        top.paint(metal)
        top.name = Seen.glass
        cover.addChild(top.placed(0, h - 5, 0))
        if h > 80, let holes = Textures.holes(width: w - 24, height: h * 0.42, pitch: 3.6, radius: 1.25) {
            // The Mac Studio's rear exhaust.
            let grille = ModelEntity(mesh: .generatePlane(width: (w - 24) * Meshes.mm, height: h * 0.42 * Meshes.mm), materials: [Self.decal(holes)])
            grille.orientation = simd_quatf(angle: .pi, axis: [0, 1, 0])
            grille.name = Seen.solid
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
        back.name = Seen.glass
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
        walls.name = Seen.glass
        cover.addChild(walls.placed(0, lift + 5, 0))
        let liner = await Meshes.raise(inner, height: 0.3)
        liner.paint(Self.liner)
        insides.addChild(liner.placed(0, lift + 5, 0))
        let top = await Meshes.raise(outer, height: 5, chamfer: 1.4)
        top.paint(metal)
        top.name = Seen.glass
        cover.addChild(top.placed(0, lift + caseHeight - 5, 0))
        if let holes = Textures.holes(width: w - 24, height: caseHeight - 30, pitch: 21, radius: 9) {
            for (z, turn) in [(d / 2 + 0.1, Float(0)), (-d / 2 - 0.1, .pi)] {
                let lattice = ModelEntity(mesh: .generatePlane(width: (w - 24) * Meshes.mm, height: (caseHeight - 30) * Meshes.mm), materials: [Self.decal(holes)])
                lattice.orientation = simd_quatf(angle: turn, axis: [0, 1, 0])
                lattice.name = Seen.solid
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
            opening.name = Seen.solid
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
    private static let liner = Materials.surface([0.175, 0.178, 0.186], metallic: 0.4, roughness: 0.6)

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
                // A notebook's fans blow straight out through the board's back edge.
                if let outlet = fan.outlet, outlet.count == 2 {
                    outline = outline.subtracting(Path(CGRect(x: place.x - CGFloat(outlet[0] / 2 + 3), y: place.y + CGFloat(outlet[1]) - 40,
                                                              width: CGFloat(outlet[0] + 6), height: CGFloat(-outlet[1]) + 40)))
                }
            }
            let board = await Meshes.raise(outline, height: h)
            fix(board, .circuit)
            holder.addChild(board)
            // The bare gold edge that shows all the way round.
            let rim = await Meshes.raise(outline.strokedPath(StrokeStyle(lineWidth: 0.7)), height: h * 0.9, segments: 4)
            fix(rim, .gold)
            holder.addChild(rim)
            await addComponents(on: outline, board: part, to: holder)

        case .chip:
            await addChip(part, to: holder, bounds: bounds)

        case .pipe, .cable:
            let points = (part.path ?? []).filter { $0.count == 2 }.map { SIMD3($0[0], 0, $0[1]) }
            guard points.count > 1 else { return }
            var line = Path()
            for (index, point) in Airflow.resample(points, count: points.count * 8).enumerated() {
                let place = CGPoint(x: CGFloat(point.x), y: CGFloat(point.z))
                if index == 0 { line.move(to: place) } else { line.addLine(to: place) }
            }
            let isPipe = part.kind == .pipe
            let stroke = line.strokedPath(StrokeStyle(lineWidth: CGFloat(d), lineCap: isPipe ? .round : .butt, lineJoin: .round))
            let strip = await Meshes.raise(stroke, height: h, chamfer: isPipe ? h * 0.42 : 0, segments: 4)
            fix(strip, isPipe ? Look(part.tone ?? .copper) : .ribbon)
            holder.addChild(strip)

        case .cans:
            var cans = Path()
            for cell in part.cells ?? [] where cell.count == 4 {
                cans.addRoundedRect(in: CGRect(x: CGFloat(cell[0] - cell[2] / 2), y: CGFloat(cell[1] - cell[3] / 2), width: CGFloat(cell[2]), height: CGFloat(cell[3])),
                                    cornerSize: CGSize(width: 0.8, height: 0.8))
            }
            let boxes = await Meshes.raise(cans, height: h, chamfer: 0.25, segments: 2)
            fix(boxes, Look(part.tone ?? .silver))
            holder.addChild(boxes)

        case .fins:
            var strips = Path()
            var x = -w / 2
            while x < w / 2 {
                strips.addRect(CGRect(x: CGFloat(x), y: CGFloat(-d / 2), width: 0.7, height: CGFloat(d)))
                x += 2.1
            }
            let fins = await Meshes.raise(strips, height: h)
            fix(fins, Look(part.tone ?? .copper))
            holder.addChild(fins)

        case .heatsink:
            let base = await Meshes.slab(width: w, depth: d, height: h * 0.18, radius: 3)
            fix(base, Look(part.tone ?? .copper))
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
            node(cell, base: [0.045, 0.046, 0.05], roughness: 0.42)
            // The pouch's folded edge.
            let seam = await Meshes.raise(Meshes.outline(width: w - 5, depth: d - 5, radius: 2).strokedPath(StrokeStyle(lineWidth: 0.5)), height: 0.12, segments: 3)
            fix(seam, .seam)
            holder.addChild(seam.placed(0, h, 0))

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
            if part.label == nil { fix(block, .plastic) }
            if part.kind == .speaker, min(w, d) > 12 {
                // The driver: a long oval with a rolled edge.
                let oval = Meshes.outline(width: w * 0.62, depth: d * 0.8, radius: w * 0.31)
                let driver = await Meshes.raise(oval.subtracting(Meshes.outline(width: w * 0.62 - 3, depth: d * 0.8 - 3, radius: w * 0.31 - 1.5)), height: 0.5, chamfer: 0.15, segments: 6)
                fix(driver, .driver)
                holder.addChild(driver.placed(0, h, 0))
            }
            if part.label != nil { node(block, base: [0.055, 0.055, 0.06], roughness: 0.6) }

        case .spreader:
            let plate = await Meshes.slab(width: w, depth: d, height: h, radius: 5, chamfer: 0.2)
            holder.addChild(plate)
            fix(plate, Look(part.tone ?? .silver))
        }
    }

    /// Where a part sits on a board, in the board's own flat coordinates.
    private static func position(of part: MacBody.Part, on board: MacBody.Part) -> CGPoint {
        let offset = SIMD3(part.at[0] - board.at[0], part.at[1] - board.at[1], part.at[2] - board.at[2])
        if let roll = board.roll { return CGPoint(x: CGFloat(roll > 0 ? offset.y : -offset.y), y: CGFloat(offset.z)) }
        if let tilt = board.tilt { return CGPoint(x: CGFloat(offset.x), y: CGFloat(tilt > 0 ? -offset.y : offset.y)) }
        return CGPoint(x: CGFloat(offset.x), y: CGFloat(offset.z))
    }

    /// Neat groups of small parts, laid out the way a real board is: power chips in rows with
    /// their coils, controllers ringed by tiny capacitors, and a few under metal shields.
    private func addComponents(on outline: Path, board: MacBody.Part, to holder: Entity) async {
        let box = outline.boundingRect
        var random = SplitMix(state: 11)
        var black = Path(), coils = Path(), shields = Path(), specks = Path(), gold = Path()
        var taken = body.parts.filter { ![.board, .pipe, .cable, .cans, .speaker, .spreader].contains($0.kind) }.map { part in
            let place = Self.position(of: part, on: board)
            return CGRect(x: place.x - CGFloat(part.size[0] / 2 + 1.5), y: place.y - CGFloat(part.size[2] / 2 + 1.5),
                          width: CGFloat(part.size[0] + 3), height: CGFloat(part.size[2] + 3))
        }
        taken += body.parts.filter { $0.kind == .cans }.flatMap { part in
            let place = Self.position(of: part, on: board)
            return (part.cells ?? []).filter { $0.count == 4 }.map {
                CGRect(x: place.x + CGFloat($0[0] - $0[2] / 2 - 1), y: place.y + CGFloat($0[1] - $0[3] / 2 - 1), width: CGFloat($0[2] + 2), height: CGFloat($0[3] + 2))
            }
        }
        func number(_ low: Float, _ high: Float) -> CGFloat { CGFloat(random.next(in: low...high)) }
        for _ in 0..<2600 {
            // Everything sits on a grid, square to the board.
            let x = (box.minX + number(0, 1) * box.width).rounded(), y = (box.minY + number(0, 1) * box.height).rounded()
            let kind = random.next(in: 0...1)
            let size: CGSize = kind < 0.10 ? CGSize(width: number(9, 15).rounded(), height: number(8, 12).rounded())
                : kind < 0.36 ? CGSize(width: number(5, 11).rounded(), height: number(5, 8).rounded())
                : kind < 0.70 ? CGSize(width: number(3, 6).rounded() * 3.4, height: 5)
                : CGSize(width: number(4, 9).rounded(), height: number(2, 5).rounded())
            let spot = CGRect(origin: CGPoint(x: x, y: y), size: size)
            let room = spot.insetBy(dx: -1.2, dy: -1.2)
            let corners = [CGPoint(x: room.minX, y: room.minY), CGPoint(x: room.maxX, y: room.minY), CGPoint(x: room.minX, y: room.maxY),
                           CGPoint(x: room.maxX, y: room.maxY), CGPoint(x: room.midX, y: room.midY)]
            guard corners.allSatisfy({ outline.contains($0, eoFill: false) }), !taken.contains(where: { $0.intersects(room) }) else { continue }
            taken.append(spot.insetBy(dx: -0.6, dy: -0.6))
            if kind < 0.10 {
                shields.addRoundedRect(in: spot, cornerSize: CGSize(width: 0.6, height: 0.6))
            } else if kind < 0.36 {
                black.addRect(spot.insetBy(dx: 1.1, dy: 1.1))
                var along = spot.minX + 0.6
                while along < spot.maxX - 0.8 {
                    specks.addRect(CGRect(x: along, y: spot.minY, width: 0.55, height: 0.8))
                    specks.addRect(CGRect(x: along, y: spot.maxY - 0.8, width: 0.55, height: 0.8))
                    along += 1.15
                }
            } else if kind < 0.70 {
                var along = spot.minX
                while along < spot.maxX - 2.5 {
                    coils.addRoundedRect(in: CGRect(x: along, y: spot.minY, width: 2.8, height: 2.8), cornerSize: CGSize(width: 0.4, height: 0.4))
                    specks.addRect(CGRect(x: along + 0.3, y: spot.minY + 3.5, width: 0.8, height: 1.3))
                    specks.addRect(CGRect(x: along + 1.7, y: spot.minY + 3.5, width: 0.8, height: 1.3))
                    along += 3.4
                }
            } else {
                var row = spot.minY
                while row < spot.maxY - 0.5 {
                    var along = spot.minX
                    while along < spot.maxX - 0.8 {
                        if random.next(in: 0...1) > 0.18 { specks.addRect(CGRect(x: along, y: row, width: 0.9, height: 0.5)) }
                        along += 1.5
                    }
                    row += 1.1
                }
            }
        }
        // Screw holes, ringed with gold.
        for _ in 0..<60 {
            let place = CGPoint(x: box.minX + number(0, 1) * box.width, y: box.minY + number(0, 1) * box.height)
            let spot = CGRect(x: place.x - 2.2, y: place.y - 2.2, width: 4.4, height: 4.4)
            guard outline.contains(CGPoint(x: spot.minX, y: spot.minY), eoFill: false), outline.contains(CGPoint(x: spot.maxX, y: spot.maxY), eoFill: false),
                  !taken.contains(where: { $0.intersects(spot) }) else { continue }
            taken.append(spot.insetBy(dx: -22, dy: -14))
            gold.addPath(Path(ellipseIn: spot).subtracting(Path(ellipseIn: spot.insetBy(dx: 1.1, dy: 1.1))))
        }
        for (path, height, look) in [(black, Float(0.9), Look.package), (coils, 1.3, .coil), (shields, 1.4, .shield),
                                         (specks, 0.45, .speck), (gold, 0.12, .gold)] where !path.isEmpty {
            let entity = await Meshes.raise(path, height: height, segments: 2)
            fix(entity, look)
            holder.addChild(entity.placed(0, board.size[1], 0))
        }
    }

    /// The chip package: one die split into CPU and GPU areas, with memory beside it.
    private func addChip(_ part: MacBody.Part, to holder: Entity, bounds: (Float, Float, Float, Float, Float?) -> BoundingBox) async {
        let w = part.size[0], h = part.size[1], d = part.size[2]
        let modules = chip.contains("Ultra") ? 8 : chip.contains("Max") ? 4 : 2
        // In notebooks the package is turned, with the memory in front of and behind the die.
        let isTurned = d > w
        let substrate = await Meshes.slab(width: w, depth: d, height: h * 0.45, radius: 1.5, chamfer: 0.15)
        fix(substrate, .substrate)
        holder.addChild(substrate)
        // The gold line and the metal frame that stiffen the package.
        let outside = Meshes.outline(width: w - 1, depth: d - 1, radius: 1.2), inside = Meshes.outline(width: w - 3.4, depth: d - 3.4, radius: 0.8)
        let frame = await Meshes.raise(outside.subtracting(inside), height: h * 0.2, chamfer: 0.08, segments: 4)
        fix(frame, .shield)
        holder.addChild(frame.placed(0, h * 0.45, 0))
        let trace = Meshes.outline(width: w + 2.2, depth: d + 2.2, radius: 2)
        let line = await Meshes.raise(trace.subtracting(Meshes.outline(width: w + 0.8, depth: d + 0.8, radius: 1.6)), height: 0.15, segments: 4)
        fix(line, .gold)
        holder.addChild(line)
        let dieWidth = isTurned ? w * 0.74 : w * 0.52, dieDepth = isTurned ? d * 0.44 : d * 0.84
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
                                  base: [0.52, 0.53, 0.56], metallic: 0.85, roughness: 0.2))
        }
        let memory = Entity()
        let perSide = modules / 2
        for index in 0..<modules {
            let side: Float = index < perSide ? -1 : 1
            let slot = Float(index % perSide)
            if isTurned {
                let width = (w - 5) / Float(perSide), depth = (d - 5 - dieDepth) / 2 - 1
                let module = await Meshes.slab(width: width - 1, depth: depth, height: h * 0.45, radius: 0.5, chamfer: 0.1)
                memory.addChild(module.placed(-(w - 5) / 2 + width * (slot + 0.5), h * 0.45, side * (dieDepth / 2 + 1 + depth / 2)))
                continue
            }
            let depth = dieDepth / Float(perSide)
            let module = await Meshes.slab(width: w * 0.17, depth: depth - 1.4, height: h * 0.4, radius: 0.5, chamfer: 0.1)
            memory.addChild(module.placed(side * w * 0.375, h * 0.45, -dieDepth / 2 + depth * (slot + 0.5)))
        }
        holder.addChild(memory)
        parts.append(PartNode(id: "memory", label: "Memory", group: .memory, entity: memory,
                              bounds: isTurned ? bounds(0, dieDepth / 2 + (d - dieDepth) / 4, w * 0.8, (d - dieDepth) / 2, nil)
                                  : bounds(w * 0.375, 0, w * 0.17, dieDepth, nil),
                              base: [0.04, 0.04, 0.044], roughness: 0.32))
    }

    static let blades = 13

    private func addFan(_ part: MacBody.Part, to holder: Entity, bounds: BoundingBox) async {
        let index = part.fan ?? 0
        // The body file describes the fullest layout; the Mac knows how many it really has.
        guard index < fanCount else { return }
        let diameter = part.size[0], h = part.size[1], radius = diameter / 2
        func circle(_ r: Float) -> Path { Path(ellipseIn: CGRect(x: CGFloat(-r), y: CGFloat(-r), width: CGFloat(r * 2), height: CGFloat(r * 2))) }
        // The housing is a drum with a mouth on the side that faces the heatsink.
        var shape = circle(radius)
        if let outlet = part.outlet, outlet.count == 2 {
            let reach = CGFloat(outlet[1]), width = CGFloat(outlet[0])
            shape = shape.union(Path(CGRect(x: -width / 2, y: min(reach, 0), width: width, height: abs(reach))))
        }
        let inlet = radius * (part.kind == .blower ? 0.52 : 0.76)
        let floor = await Meshes.raise(shape, height: 0.5, segments: 20)
        fix(floor, .housing)
        holder.addChild(floor)
        let wall = await Meshes.raise(shape.subtracting(circle(radius - 1.4)), height: h - 1, segments: 20)
        fix(wall, .housing)
        holder.addChild(wall)
        let lid = await Meshes.raise(shape.subtracting(circle(inlet)), height: 0.7, chamfer: 0.25, segments: 20)
        fix(lid, .housing)
        holder.addChild(lid.placed(0, h - 0.7, 0))
        // The rolled lip around the inlet catches the light.
        let lip = await Meshes.raise(circle(inlet + 0.9).subtracting(circle(inlet)), height: 0.35, chamfer: 0.12, segments: 20)
        fix(lip, .lip)
        holder.addChild(lip.placed(0, h, 0))

        let rotor = Entity().placed(0, 0.7, 0)
        let hubRadius = radius * (part.kind == .blower ? 0.26 : 0.36)
        let hub = ModelEntity(mesh: .generateCylinder(height: (h - 1.4) * Meshes.mm, radius: hubRadius * Meshes.mm),
                              materials: [Materials.surface([0.10, 0.10, 0.11], metallic: 0.4, roughness: 0.3)])
        rotor.addChild(hub.placed(0, (h - 1.4) / 2, 0))
        if let mesh = Meshes.impeller(radius: radius - 2.6, hub: hubRadius, height: h - 2.4, blades: Self.blades) {
            rotor.addChild(ModelEntity(mesh: mesh, materials: [Materials.surface([0.30, 0.31, 0.33], metallic: 0.5, roughness: 0.38)]))
        }
        holder.addChild(rotor)
        let blur = ModelEntity(mesh: .generateCylinder(height: 0.2 * Meshes.mm, radius: (inlet - 0.4) * Meshes.mm), materials: [])
        holder.addChild(blur.placed(0, h - 0.9, 0))
        fans.append(FanNode(index: index, rotor: rotor, blur: blur))
        parts.append(PartNode(id: part.id, label: part.label ?? "Fan", group: nil, fan: index, entity: Entity(), bounds: bounds, base: .zero))
    }
}
