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
    /// Lies over the chip, and fades when you look at something beneath it.
    var isAbove = false
    /// Hangs from the top of the case, so what you see is its underside.
    var hangs = false
    private let base: SIMD3<Double>
    private let metallic: Float
    private let roughness: Float
    /// How much of the heat colour it takes on. Cooling parts have no sensor of their own, so they
    /// only hint at the chip's temperature.
    private let strength: Double
    private var shown: (temperature: Double?, selected: Bool)?

    init(id: String, label: String, group: SensorGroup?, fan: Int? = nil, entity: Entity, bounds: BoundingBox,
         base: SIMD3<Double>, metallic: Float = 0, roughness: Float = 0.5, strength: Double = 1) {
        self.id = id
        self.label = label
        self.group = group
        self.fan = fan
        self.entity = entity
        self.bounds = bounds
        self.base = base
        self.metallic = metallic
        self.roughness = roughness
        self.strength = strength
        tint(nil, selected: false)
    }

    var anchor: SIMD3<Float> { [bounds.center.x, hangs ? bounds.min.y : bounds.max.y, bounds.center.z] }

    /// - Returns: Whether it looks different now.
    @discardableResult
    func tint(_ temperature: Double?, selected: Bool) -> Bool {
        // Repainting is cheap but not free, so skip changes too small to see.
        if let shown, shown.selected == selected {
            switch (shown.temperature, temperature) {
            case (nil, nil): return false
            case let (old?, new?) where abs(old - new) < 1: return false
            default: break
            }
        }
        shown = (temperature, selected)
        entity.paint(Materials.heated(base, metallic: metallic, roughness: roughness, temperature: temperature,
                                      strength: strength, selected: selected))
        return true
    }
}

@MainActor
final class FanNode {
    let index: Int
    /// 1 for clockwise, seen from the inlet, and -1 for the other way.
    let direction: Float
    let rotor: Entity
    /// After this much of a turn, in radians, the blades look the same again.
    let gap: Float
    /// Fast blades run together into a grey haze.
    let blur: ModelEntity
    let blurRadius: Float
    /// How dense that is, from 0 to 1.
    var haze: Float = 0
    var angle: Float = 0

    init(index: Int, direction: Float, rotor: Entity, blades: Int, blur: ModelEntity, blurRadius: Float) {
        self.index = index
        self.direction = direction
        self.rotor = rotor
        gap = 2 * .pi / Float(blades)
        self.blur = blur
        self.blurRadius = blurRadius
    }
}

/// Turns a body file into entities. The cases are in Notebook.swift and Desktops.swift, and
/// what's inside them in Parts.swift.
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
    /// The insides that lie over the chip.
    let above = Entity()
    var parts: [PartNode] = []
    var fans: [FanNode] = []
    var outline = Outline()

    var shell: MacBody.Shell { body.shell }
    /// The lit screen, and how to redraw it when the wallpaper changes.
    private var screen: (entity: ModelEntity, look: Textures.Screen)?
    /// The light a notebook's screen throws on its deck, and where the keyboard is on it.
    var glow: (entity: ModelEntity, keys: CGRect)?

    init(body: MacBody, finish: Finish, chip: String, fanCount: Int) {
        self.body = body
        self.finish = finish
        self.chip = chip
        self.fanCount = fanCount
    }

    /// - Parameter wallpaper: Loads the picture for the Mac's screen. Without one, Waft paints its own.
    func build(wallpaper: @escaping @Sendable () async -> CGImage? = { nil }) async {
        async let picture = wallpaper()
        root.addChild(cover)
        root.addChild(insides)
        insides.addChild(above)
        switch body.kind {
        case .laptop: buildLaptop()
        case .box: buildBox()
        case .display: buildDisplay()
        case .tower: buildTower()
        }
        addPorts()
        body.parts.forEach(add)
        await show(picture)
        await Meshes.finish()
        whenRaised.forEach { $0() }
        whenRaised = []
        joinFixed()
        glass = cover.clone(recursive: true)
        keepGlass(glass)
        glass.isEnabled = false
        root.addChild(glass)
        addShadow()
    }

    // MARK: - Enclosures

    /// What can only be done once every shape is there.
    var whenRaised: [() -> Void] = []
    /// Parts inside that never move or change colour, by what they're made of.
    private var fixed: [Look: [Entity]] = [:]
    private var fixedAbove: [Look: [Entity]] = [:]
    /// Whether the part being built lies over the chip.
    var isAddingAbove = false

    enum Look: Hashable, CaseIterable {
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

    func fix(_ entity: Entity, _ look: Look) {
        if isAddingAbove { fixedAbove[look, default: []].append(entity) } else { fixed[look, default: []].append(entity) }
    }

    private func joinFixed() {
        for (pieces, parent) in [(fixed, insides), (fixedAbove, above)] {
            for look in Look.allCases {
                guard let entities = pieces[look], let joined = Meshes.join(entities, in: parent) else { continue }
                joined.paint(look.material)
                parent.addChild(joined)
                entities.forEach { $0.removeFromParent() }
            }
        }
        (fixed, fixedAbove) = ([:], [:])
    }

    /// Pieces of the cover that stay in view, by name, when the case turns to glass.
    enum Seen { static let glass = "glass", faint = "faint glass", solid = "solid" }

    /// Keeps the named pieces of a copy of the cover, and drops everything else.
    private func keepGlass(_ entity: Entity) {
        for child in Array(entity.children) {
            switch child.name {
            // A desktop Mac is seen from further away, so its walls need to be a little darker to show.
            case Seen.glass: child.paint(body.kind == .laptop ? Materials.smoke : Materials.darkSmoke)
            case Seen.faint: child.paint(Materials.faintSmoke)
            case Seen.solid: break
            default:
                if child is ModelEntity || child.children.isEmpty { child.removeFromParent() } else { keepGlass(child) }
            }
        }
    }

    func addScreen(_ look: Textures.Screen, to parent: Entity, place: (ModelEntity) -> Void) {
        let entity = ModelEntity(mesh: .generatePlane(width: look.width * Meshes.mm, depth: look.height * Meshes.mm), materials: [])
        place(entity)
        parent.addChild(entity)
        screen = (entity, look)
    }

    /// Puts a picture on the Mac's screen, or Waft's own if there isn't one.
    func show(_ wallpaper: CGImage?) async {
        guard let (entity, look) = screen else { return }
        let keys = glow?.keys
        let (picture, thrown) = await Task.detached(priority: .userInitiated) {
            let picture = look.draw(wallpaper)
            return (picture, picture.flatMap { picture in keys.flatMap { Textures.glow(of: picture, keys: $0) } })
        }.value
        light(entity, with: Textures.texture(picture))
        throwLight(of: thrown)
    }

    /// Leaves the picture on the screen to someone else, for films.
    /// - Returns: What to draw it into, as light, and what the glass leaves of it: white, with black corners and camera housing.
    func lendScreen(scale: CGFloat) throws -> (picture: LowLevelTexture, glass: CGImage)? {
        guard let (entity, look) = screen, let glass = look.draw(Textures.white, scale: scale) else { return nil }
        let picture = try LowLevelTexture(descriptor: .init(pixelFormat: .rgba16Float, width: glass.width, height: glass.height,
                                                            mipmapLevelCount: 1 + Int(log2(Double(max(glass.width, glass.height)))), textureUsage: [.shaderRead, .shaderWrite]))
        light(entity, with: try TextureResource(from: picture))
        return (picture, glass)
    }

    /// Where a point on the screen is, and how far the screen leans back. 0, 0 is its middle, and 1 its height.
    func screenPoint(_ x: Float, _ y: Float) -> (point: SIMD3<Float>, lean: Float)? {
        guard let (entity, look) = screen else { return nil }
        let out = entity.convert(direction: [0, 1, 0], to: root)
        return (entity.convert(position: SIMD3(x, 0, y) * look.height * Meshes.mm, to: root), asin(normalize(out).y))
    }

    private func throwLight(of picture: CGImage?) {
        guard let glow, let texture = Textures.texture(picture) else { return }
        glow.entity.model?.materials = [Self.decal(texture)]
    }

    private func light(_ entity: ModelEntity, with texture: TextureResource?) {
        guard let texture else { return }
        var material = UnlitMaterial(applyPostProcessToneMap: false)
        material.color = .init(tint: .white, texture: .init(texture, sampler: .init(Self.sampler())))
        entity.model?.materials = [material]
    }

    /// Clamped so edges never show the opposite side, and sharp at shallow angles.
    private static func sampler(repeats: Bool = false) -> MTLSamplerDescriptor {
        let sampler = MTLSamplerDescriptor()
        sampler.minFilter = .linear
        sampler.magFilter = .linear
        sampler.mipFilter = .linear
        sampler.maxAnisotropy = 8
        if repeats { sampler.sAddressMode = .repeat }
        return sampler
    }

    static func decal(_ texture: TextureResource, opacity: Float = 1, repeats: Bool = false) -> UnlitMaterial {
        var material = UnlitMaterial()
        material.color = .init(tint: .white, texture: .init(texture, sampler: .init(sampler(repeats: repeats))))
        material.blending = .transparent(opacity: .init(floatLiteral: opacity))
        // Otherwise one see-through layer hides whatever is drawn behind it next.
        material.writesDepth = false
        return material
    }

    /// Draws what's painted on the closed case, such as a grille, and the shadow on the desk before the air in
    /// front of them. Left to itself, RealityKit goes by the distance to the middle of each, and sometimes
    /// draws a grille over the air that comes out of it. While the case is see-through, that works better.
    func orderLayers(under air: Entity?, isClosed: Bool) {
        func arrange(_ entity: Entity) {
            if let model = entity.components[ModelComponent.self], !model.materials.isEmpty, !model.materials.contains(where: \.isSolid) {
                entity.components.set(ModelSortGroupComponent(group: Self.layers, order: 0))
            }
            entity.children.forEach(arrange)
        }
        func forget(_ entity: Entity) {
            entity.components.remove(ModelSortGroupComponent.self)
            entity.children.forEach(forget)
        }
        for entity in [cover, shadow, glass, insides].compactMap({ $0 }) { arrange(entity) }
        for fan in fans { fan.blur.components.set(ModelSortGroupComponent(group: Self.layers, order: 1)) }
        air?.components.set(ModelSortGroupComponent(group: Self.layers, order: 2))
    }

    private static let layers = ModelSortGroup(depthPass: nil)
    private var shadow: Entity?

    private func addShadow() {
        // An iMac touches the desk only with its foot.
        let width = body.kind == .display ? 130 : shell.width, margin: Float = 130
        guard let texture = Textures.shadow(width: width, depth: shell.depth, radius: shell.cornerRadius, margin: margin) else { return }
        let plane = ModelEntity(mesh: .generatePlane(width: (width + margin * 2) * Meshes.mm, depth: (shell.depth + margin * 2) * Meshes.mm), materials: [Self.decal(texture)])
        // An iMac's foot turns to glass, so its shadow goes too.
        (body.kind == .display ? cover : root).addChild(plane.placed(0, -0.3, 0))
        shadow = plane
    }

    /// The inside of the case, darker than the outside so the parts stand out.
    static let edge = Materials.surface([0.44, 0.44, 0.46], roughness: 0.8)
    static let liner = Materials.surface([0.175, 0.178, 0.186], metallic: 0.4, roughness: 0.6)
}
