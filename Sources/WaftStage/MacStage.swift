import AppKit
import Metal
import QuartzCore
import RealityKit
import WaftCore

/// What the stage shows. The app sends a new one whenever readings change.
public struct StageReading: Equatable, Sendable {
    public var temperatures: [SensorGroup: Double]
    public var fans: [Fan]
    public var watts: Double?

    public init(temperatures: [SensorGroup: Double] = [:], fans: [Fan] = [], watts: Double? = nil) {
        self.temperatures = temperatures
        self.fans = fans
        self.watts = watts
    }
}

public struct StageLabel: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String
    public var group: SensorGroup?
    public var fan: Int?
    public var point: CGPoint
}

/// How much is moving, so the app can pick a frame rate.
public enum StageMotion: Comparable, Sendable {
    /// Nothing. Drawing can stop.
    case still
    /// Air and fans.
    case gentle
    /// The camera, or fans too fast for a low frame rate.
    case full
}

/// The 3D Mac: scene, camera and renderer. Draws into any Metal texture, so the
/// app and the snapshot tool share it.
@MainActor
public final class MacStage {
    public let body: MacBody
    public var reading = StageReading()
    public var selection: String?
    public var reduceMotion = false
    public var background = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1) { didSet { adaptToBackground() } }
    public internal(set) var rig: CameraRig

    private let renderer: RealityRenderer
    private let enlarger: Enlarger?
    private let camera = PerspectiveCamera()
    /// A plain wall behind everything, because translucent wisps don't blend correctly onto a clear
    /// background. The renderer has a background colour too, but that doubles the memory for every pixel.
    private let backdrop = ModelEntity(mesh: .generatePlane(width: 100, height: 100), materials: [])
    private var isCameraMoving = false
    let builder: MacBuilder
    private let air: Air?
    /// Draws only the air while the camera rests. Nil where that's not possible.
    private(set) var airPass: AirPass?
    /// False draws everything with RealityKit, to compare the two.
    public var drawsAirAlone = true
    /// Goes up whenever the Mac looks different from where it's seen now.
    private var version = 0
    /// Goes up whenever its parts glow differently.
    private var glow = 0
    private var shownLabels: (view: CameraRig.View, size: CGSize, labels: [StageLabel])?
    private var airOnDark: UnlitMaterial?
    private var airOnLight: UnlitMaterial?
    private var isOnDark: Bool?
    private let heat: ModelEntity?
    private var shownHeat: (Double, Float)?
    private var room: StageRoom?
    private var levels: [Int: Float] = [:]
    /// What each fan appears to be doing. Real readings jump, so this eases between them.
    private var shownRPM: [Int: Float] = [:]
    private var shownOpenness: Float?
    /// How far the parts over the chip have faded, from 0 to 1.
    private(set) var veil: Float = 0

    /// Fans turn this many times slower than the hardware. At real speed they would
    /// strobe, and any faster than this the blades can appear to spin backwards.
    static let fanSlowdown: Float = 130

    /// - Parameter wallpaper: Loads the picture for the Mac's screen. Without one, Waft paints its own.
    public init(body: MacBody, finish: Finish, chip: String, fanCount: Int, wallpaper: @escaping @Sendable () async -> CGImage? = { nil }) async throws {
        let body = body.fitted(fans: fanCount)
        self.body = body
        defer { Meshes.forget() }
        async let studio = Textures.studio(), enlarging = Enlarger()
        renderer = try RealityRenderer()
        builder = MacBuilder(body: body, finish: finish, chip: chip, fanCount: fanCount)
        await builder.build(wallpaper: wallpaper)
        enlarger = await enlarging

        let shell = body.shell
        let isLaptop = body.kind == .laptop
        let radius = body.radius * Meshes.mm
        let degrees = Float.pi / 180
        let fit = radius / tan(CameraRig.fieldOfView * degrees / 2)
        // Bounding spheres overstate flat and tall shapes, so frame each kind by eye.
        let (outside, inside): (Float, Float) = switch body.kind {
        case .laptop: (1.26, 0.72)
        case .box: (1.16, 0.80)
        case .display: (0.98, 0.50)
        case .tower: (1.12, 0.86)
        }
        // Macs that breathe or open at the bottom can be looked at from below.
        let lowest: Float = switch body.kind {
        case .laptop: 0.06
        case .box: body.cover == .bottom ? -1.45 : -0.5
        case .display: -0.3
        case .tower: -0.2
        }
        rig = CameraRig(
            home: .init(yaw: body.outside.yaw * degrees, pitch: body.outside.pitch * degrees, distance: fit * outside,
                        target: SIMD3(0, body.height * (isLaptop ? 0.30 : 0.38), isLaptop ? -shell.depth * 0.12 : 0) * Meshes.mm),
            inside: .init(yaw: body.inside.yaw * degrees, pitch: body.inside.pitch * degrees, distance: fit * inside,
                          target: Self.interiorCenter(body)), lowest: lowest)

        // Fanless Macs warm up as a whole instead of moving air.
        if fanCount == 0, let texture = Textures.halo {
            let plane = ModelEntity(mesh: .generatePlane(width: shell.width * 0.9 * Meshes.mm, depth: shell.depth * 0.9 * Meshes.mm),
                                    materials: [MacBuilder.decal(texture, opacity: 0)])
            // It starts at the chip, but not so far to the side that it leaves the case.
            let chip = body.parts.first { $0.kind == .chip }?.at[0] ?? 0
            builder.root.addChild(plane.placed(chip * 0.7, (isLaptop ? NotebookBase(shell).top : shell.height) + 0.3, -shell.depth * 0.2))
            heat = plane
        } else {
            heat = nil
        }
        air = Air(Airflow.bundles(in: body))

        if let air {
            // Not all of a Mac opens: an iMac's front and frame stay.
            let rest = builder.root.children.filter { $0 !== builder.cover && $0 !== builder.insides && $0 !== builder.glass }
            builder.root.addChild(air.entity)
            airPass = await AirPass(air, fans: builder.fans, cover: [builder.cover], rest: Array(rest), insides: [builder.glass] + builder.insides.children.filter { $0 !== builder.above },
                                    above: [builder.above])
            airOnLight = Textures.airOnLight.map { MacBuilder.decal($0) }
            // On a dark background strands add their light together, as they do on film.
            var adding = UnlitMaterial.Program.Descriptor()
            adding.blendMode = .add
            airOnDark = Textures.airOnDark.map { MacBuilder.decal($0) }
            if let texture = airOnDark {
                var material = UnlitMaterial(program: await .init(descriptor: adding))
                material.color = texture.color
                material.blending = texture.blending
                material.writesDepth = false
                airOnDark = material
            }
        }

        renderer.entities.append(builder.root)
        camera.camera.fieldOfViewInDegrees = CameraRig.fieldOfView
        camera.camera.near = 0.01
        backdrop.position.z = -20
        camera.addChild(backdrop)
        renderer.entities.append(camera)
        renderer.activeCamera = camera
        renderer.cameraSettings.isToneMappingEnabled = false
        renderer.cameraSettings.antialiasing = .multisample4X
        if let studio = await studio {
            renderer.lighting.resource = try await EnvironmentResource(equirectangular: studio)
        }
        let sun = DirectionalLight()
        sun.light.intensity = 700
        // Far enough to the left that edges only glint while the Mac turns, not in the opening view.
        sun.look(at: .zero, from: [-1.2, 1.05, 0.25], relativeTo: nil)
        renderer.entities.append(sun)
        // Some open where the main light doesn't reach.
        let opening: SIMD3<Float>? = switch body.cover {
        case .top: nil
        case .bottom: [-0.5, -1, 0.7]
        case .back: [0.4, 0.6, -1]
        case .side: [1, 0.5, 0.5]
        }
        if let opening {
            let fill = DirectionalLight()
            fill.light.intensity = body.cover == .bottom ? 3200 : 1400
            fill.look(at: .zero, from: opening, relativeTo: nil)
            renderer.entities.append(fill)
        }
        adaptToBackground()
        _ = step(0)
    }

    /// On a dark background the room gets darker too, and air has to glow to be seen.
    private func adaptToBackground() {
        version += 1
        // Only with tone mapping "on" here does the colour come out as it went in.
        backdrop.model?.materials = [UnlitMaterial(color: NSColor(cgColor: background) ?? .white, applyPostProcessToneMap: true)]
        let parts = background.converted(to: CGColorSpace(name: CGColorSpace.sRGB)!, intent: .defaultIntent, options: nil)?.components ?? [1]
        let isDark = parts[0] < 0.5
        guard isDark != isOnDark else { return }
        isOnDark = isDark
        renderer.lighting.intensityExponent = isDark ? -1.05 : -0.45
        guard let material = isDark ? airOnDark : airOnLight else { return }
        air?.paint(material)
    }

    private static func interiorCenter(_ body: MacBody) -> SIMD3<Float> {
        guard let chip = body.parts.first(where: { $0.kind == .chip }), chip.at.count == 3 else { return .zero }
        // Between the chip and the middle of the case, so both stay in view.
        let middle = SIMD3<Float>(0, body.kind == .laptop ? 4 : body.shell.height * 0.45, 0)
        let weight: Float = switch body.kind {
        case .laptop: 0.4
        case .box, .tower: 0.15
        case .display: 0
        }
        return (SIMD3(chip.at[0], chip.at[1], chip.at[2]) * weight + middle * (1 - weight)) * Meshes.mm
    }

    // MARK: - Frame

    @discardableResult
    public func step(_ dt: Float) -> StageMotion {
        // Before it sets off, frames are few and far between. The time since the last one isn't part of the way.
        isCameraMoving = rig.step(isCameraMoving ? dt : min(dt, 1.0 / 60), animated: !reduceMotion)
        let open = rig.openness

        // The case turns to smoky glass where it stands, so the vents stay where they belong.
        if shownOpenness != open {
            if shownOpenness == nil || (shownOpenness == 0) != (open == 0) { builder.orderLayers(under: air?.entity, isClosed: open == 0) }
            shownOpenness = open
            builder.cover.isEnabled = open < 0.995
            builder.insides.isEnabled = open > 0
            builder.glass.isEnabled = open > 0
            if open > 0 {
                builder.cover.components.set(OpacityComponent(opacity: 1 - open))
            } else {
                builder.cover.components.remove(OpacityComponent.self)
            }
            if open > 0, open < 0.995 {
                builder.glass.components.set(OpacityComponent(opacity: open))
            } else {
                builder.glass.components.remove(OpacityComponent.self)
            }
        }

        let isFading = fadeAbove(dt), isChanging = easeFans(dt)
        var motion = max(isCameraMoving || isChanging || isFading ? .full : .still, moveAir(dt))
        if open > 0 {
            for part in builder.parts where part.tint(part.group.flatMap { reading.temperatures[$0] }, selected: part.id == selection) { glow += 1 }
            motion = max(motion, spinFans(dt))
        }
        warmCase(open: open)
        return motion
    }

    /// In some Macs the fans lie over the chip. They fade while you look at something beneath them.
    /// - Returns: True while they're still changing.
    private func fadeAbove(_ dt: Float) -> Bool {
        guard !builder.above.children.isEmpty else { return false }
        let picked = selection.flatMap { id in builder.parts.first { $0.id == id } }
        let goal: Float = picked.map { $0.isAbove ? 0 : 1 } ?? 0
        guard veil != goal else { return false }
        veil = reduceMotion || abs(goal - veil) < 0.01 ? goal : veil + (goal - veil) * (1 - exp(-dt * 8))
        if veil == 0 {
            builder.above.components.remove(OpacityComponent.self)
        } else {
            builder.above.components.set(OpacityComponent(opacity: 1 - 0.9 * veil))
        }
        return veil != goal
    }

    /// Fans read 5,400 rpm and then 0 half a second later, but nothing with weight stops like
    /// that. Move towards each reading the way a real blade gathers and loses speed.
    /// - Returns: True while there's still a visible way to go.
    private func easeFans(_ dt: Float) -> Bool {
        var isChanging = false
        for fan in reading.fans {
            let goal = Float(fan.rpm), shown = shownRPM[fan.id] ?? 0
            let time: Float = goal > shown ? 0.5 : 0.9
            var next = shown + (goal - shown) * (1 - exp(-dt / time))
            if abs(goal - next) < 12 { next = goal }
            shownRPM[fan.id] = next
            if abs(goal - next) > 60 { isChanging = true }
        }
        return isChanging
    }

    private func spinFans(_ dt: Float) -> StageMotion {
        var motion = StageMotion.still
        for fan in builder.fans {
            guard let state = reading.fans.first(where: { $0.id == fan.index }) else { continue }
            let rpm = shownRPM[fan.index] ?? 0
            if rpm > 1, !reduceMotion {
                let turnsPerSecond = rpm / 60 / Self.fanSlowdown
                fan.angle -= turnsPerSecond * 2 * .pi * dt * fan.direction
                fan.angle.formTruncatingRemainder(dividingBy: 2 * .pi)
                // Blades seem to turn backwards unless each frame moves them well under the gap
                // between two. A third of it is safe, so 10 a second needs 30 frames, and 5 needs 15.
                let gapsPerSecond = turnsPerSecond * Float(MacBuilder.blades)
                motion = max(motion, gapsPerSecond > 5 ? .full : .gentle)
            }
            let blur = min(max(rpm / Float(max(state.maximum, 1)), 0), 1) * 0.45
            let bucket = (blur * 40).rounded() / 40
            if levels[fan.index] != bucket {
                levels[fan.index] = bucket
                fan.haze = bucket > 0.02 ? bucket : 0
                // While the blades stand still, their haze is part of the picture.
                if reduceMotion { glow += 1 }
                var material = UnlitMaterial()
                material.color = .init(tint: NSColor(srgbRed: FanNode.hazeShade, green: FanNode.hazeShade, blue: FanNode.hazeShade, alpha: 1))
                material.blending = .transparent(opacity: .init(floatLiteral: bucket))
                material.writesDepth = false
                fan.blur.isEnabled = fan.haze > 0
                fan.blur.model?.materials = [material]
            }
        }
        return motion
    }

    private func moveAir(_ dt: Float) -> StageMotion {
        guard let air else { return .still }
        var motion = StageMotion.still
        let chip = max(reading.temperatures[.cpu] ?? 40, reading.temperatures[.gpu] ?? 40)
        // Air leaves cooler than the chip, and warmer the harder the Mac is working.
        let load = min(max((reading.watts ?? 15) / 90, 0), 1)
        let exhaust = 30 + (chip - 30) * (0.62 + 0.3 * load)
        let warmth = Float(min(max((exhaust - 34) / 44, 0), 1))
        for airflow in air.flows {
            guard let fan = reading.fans.first(where: { $0.id == airflow.fan }) else { continue }
            let level = min((shownRPM[fan.id] ?? 0) / Float(max(fan.maximum, 1)), 1)
            // Nothing inside can be seen while the case is solid.
            airflow.update(level: airflow.isInside && rig.openness == 0 ? 0 : level, warmth: warmth, opacity: airflow.isInside ? 1 - 0.85 * veil : 1,
                           dt: reduceMotion ? 0 : dt)
            if level > 0.004, !reduceMotion { motion = max(motion, .gentle) }
        }
        return motion
    }

    private func warmCase(open: Float) {
        guard let heat, let texture = Textures.halo else { return }
        let chip = max(reading.temperatures[.cpu] ?? 30, reading.temperatures[.gpu] ?? 30)
        let strength = Float(min(max((chip - 35) / 60, 0), 1)) * (0.36 + 0.10 * open)
        if let shownHeat, abs(shownHeat.0 - chip) < 0.5, abs(shownHeat.1 - strength) < 0.01 { return }
        shownHeat = (chip, strength)
        var material = MacBuilder.decal(texture, opacity: strength)
        material.color = .init(tint: Materials.color(Thermal.rgb(chip)), texture: .init(texture))
        heat.model?.materials = [material]
        heat.isEnabled = strength > 0.01
    }

    /// Whether the next frame of this size will be nothing but air and fans.
    func isAirAlone(on texture: any MTLTexture) -> Bool { restingScene(on: texture).map { airPass?.hasPicture(of: $0) == true } ?? false }

    /// Draws one frame in a window and shows it.
    /// - Parameter completed: Called once it's on the screen, but only if this returns true. Until then
    ///   it's too early for the next one.
    public func render(on drawable: any CAMetalDrawable, dt: TimeInterval, completed: @escaping @Sendable () -> Void) throws -> Bool {
        if let frame = airAlone(on: drawable.texture) {
            frame.draw(on: drawable)
            return false
        }
        nonisolated(unsafe) let target = drawable
        try render(to: drawable.texture, dt: dt, shown: { target.present() }, completed: completed)
        return true
    }

    /// Draws one frame. The texture has to allow writing from a shader.
    /// - Parameters:
    ///   - shown: Called once the frame is there.
    ///   - completed: Called after that, once it's time for the next one.
    public func render(to texture: any MTLTexture, dt: TimeInterval, shown: @escaping @Sendable () -> Void = {}, completed: @escaping @Sendable () -> Void = {}) throws {
        let done: @Sendable () -> Void = { shown(); completed() }
        if let frame = airAlone(on: texture) { return frame.draw(completed: done) }
        guard let scene = restingScene(on: texture), let airPass else { return try renderAll(to: texture, dt: dt, completed: done) }
        // Only the glow is new, so one more look at the Mac is enough. If the last frame still needs the picture, that can wait for the next.
        if airPass.isOutdated(for: scene) {
            let picture = airPass.renew(for: scene)
            guard let frame = airPass.frame(of: scene, on: texture, isDark: isOnDark == true) else { return try renderAll(to: texture, dt: dt, completed: done) }
            guard let picture else { return frame.draw(completed: done) }
            return try renderAll(to: picture, dt: dt, withAir: false, bladesAt: scene.isTurning ? 0 : nil) { frame.draw(completed: done) }
        }
        guard airPass.isSettled(in: scene), let exposure = airPass.expose(scene) else { return try renderAll(to: texture, dt: dt, completed: done) }
        guard let position = exposure.position else {
            let frame = airPass.frame(of: scene, on: texture, isDark: isOnDark == true)
            return try renderAll(to: exposure.picture, dt: dt, withAir: false) { frame?.draw(completed: done) ?? done() }
        }
        // The Mac as it is now, and then once more for later.
        try renderAll(to: texture, dt: dt, completed: shown)
        let copy = airPass.keep(position)
        try renderAll(to: exposure.picture, dt: 0, withAir: false, bladesAt: position) { copy?.draw(completed: completed) ?? completed() }
    }

    /// What there is to see while the camera rests. Nil while more than the air moves.
    private func restingScene(on texture: any MTLTexture) -> AirPass.Scene? {
        guard airPass != nil, drawsAirAlone, !isCameraMoving, rig.openness == 0 || rig.openness == 1, veil == 0 || veil == 1, texture.pixelFormat == .bgra8Unorm_srgb else { return nil }
        let isOpen = rig.openness > 0
        return AirPass.Scene(rig: rig.view, width: texture.width, height: texture.height, version: version, solid: !isOpen ? .closed : veil == 0 ? .open : .faded,
                             isTurning: isOpen && !reduceMotion && builder.fans.contains { shownRPM[$0.index] ?? 0 > 1 }, glow: isOpen ? glow : 0)
    }

    /// A frame of nothing but air and fans, if there's a picture of the Mac to put it on.
    private func airAlone(on texture: any MTLTexture) -> AirPass.Frame? {
        guard let scene = restingScene(on: texture) else {
            airPass?.rest()
            return nil
        }
        guard airPass?.hasPicture(of: scene) == true else { return nil }
        return airPass?.frame(of: scene, on: texture, isDark: isOnDark == true)
    }

    /// Draws everything with RealityKit.
    /// - Parameters:
    ///   - other: Where to look from, if not from where the camera is.
    ///   - position: Turns all blades to one of the positions that `AirPass` keeps, and leaves the haze over them to it.
    private func renderAll(to texture: any MTLTexture, dt: TimeInterval, withAir: Bool = true, from other: CameraRig? = nil, bladesAt position: Int? = nil,
                           completed: (@Sendable () -> Void)? = nil) throws {
        let eye = other ?? rig
        if rig.openness > 0 {
            for fan in builder.fans {
                fan.rotor.orientation = simd_quatf(angle: position.map { Float($0) / Float(AirPass.positions) * fan.gap } ?? fan.angle, axis: [0, 1, 0])
                let hasHaze = position == nil && fan.haze > 0
                if fan.blur.isEnabled != hasHaze { fan.blur.isEnabled = hasHaze }
            }
        }
        camera.look(at: eye.center, from: eye.position, relativeTo: nil)
        if withAir { air?.update(eye: eye.position) }
        // Only touched when needed, because this runs for every frame of the open case.
        let hidden = withAir ? nil : air.map(\.entity).flatMap { $0.isEnabled ? $0 : nil }
        hidden?.isEnabled = false
        defer { hidden?.isEnabled = true }
        let size = Enlarger.size(for: (texture.width, texture.height))
        guard let enlarger, size != (texture.width, texture.height), let canvas = enlarger.canvas(size, like: texture) else {
            enlarger?.rest()
            let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
            return try renderer.updateAndRender(deltaTime: dt, cameraOutput: output, onComplete: { _ in completed?() })
        }
        let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: canvas.texture)), whole = Enlarger.Canvas(texture: texture)
        try renderer.updateAndRender(deltaTime: dt, cameraOutput: output, onComplete: { _ in
            enlarger.enlarge(canvas, to: whole, completed: completed)
        })
    }

    /// Draws one frame into a picture.
    public func picture(width: Int, height: Int, dt: TimeInterval = 0) async throws -> CGImage {
        try await start(width: width, height: height) { try render(to: $0, dt: dt, shown: $1) }.image()
    }

    /// The view a window opens with: the Mac at rest, before any air moves. Nil while the case is open.
    /// It can be drawn at any time, whichever way the Mac is turned, and the window never shows it.
    public func openingPicture(width: Int, height: Int) async throws -> CGImage? { try await startOpening(width: width, height: height)?.image() }

    private func startOpening(width: Int, height: Int) throws -> Exposure? {
        guard rig.openness == 0, !rig.isInside else { return nil }
        var opening = rig.arrived
        opening.current = rig.home
        let warmth = heat?.isEnabled ?? false
        heat?.isEnabled = false
        defer { heat?.isEnabled = warmth }
        return try start(width: width, height: height) { try renderAll(to: $0, dt: 0, withAir: false, from: opening, completed: $1) }
    }

    /// A frame on its way to becoming a picture.
    @MainActor private struct Exposure {
        let texture: any MTLTexture
        let isDone: AsyncStream<Void>

        func image() async throws -> CGImage {
            for await _ in isDone {}
            // A cancelled task stops waiting, and then there may be nothing in the picture yet.
            try Task.checkCancellation()
            let bytes = texture.width * 4
            var data = Data(count: bytes * texture.height)
            data.withUnsafeMutableBytes {
                texture.getBytes($0.baseAddress!, bytesPerRow: bytes, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
            }
            guard let image = CGImage.stage(data, width: texture.width, height: texture.height) else { throw CocoaError(.featureUnsupported) }
            return image
        }
    }

    private func start(width: Int, height: Int, draw: (any MTLTexture, @escaping @Sendable () -> Void) throws -> Void) throws -> Exposure {
        let size = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false)
        size.usage = [.renderTarget, .shaderRead, .shaderWrite]
        size.storageMode = .shared
        guard let texture = MTLCreateSystemDefaultDevice()?.makeTexture(descriptor: size) else { throw CocoaError(.featureUnsupported) }
        let (isDone, finish) = AsyncStream.makeStream(of: Void.self)
        try draw(texture) { finish.finish() }
        return Exposure(texture: texture, isDone: isDone)
    }

    /// Call before letting go of the stage. RealityKit keeps its full-size render
    /// targets for the next scene, about 250 MB on a Retina display, so draw a few
    /// tiny frames to make it swap them for small ones.
    public func shrink() async {
        let size = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: 16, height: 16, mipmapped: false)
        size.usage = [.renderTarget, .shaderRead]
        guard let texture = MTLCreateSystemDefaultDevice()?.makeTexture(descriptor: size) else { return }
        builder.root.isEnabled = false
        for _ in 0..<8 {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                do { try renderAll(to: texture, dt: 1.0 / 60) { done.resume() } } catch { done.resume() }
            }
        }
    }

    /// Changes the picture on the Mac's screen. Without one it shows Waft's own.
    public func show(_ wallpaper: CGImage?) async {
        await builder.show(wallpaper)
        version += 1
    }

    /// Draws the open case where nobody sees it. The first time takes the renderer a fifth of a
    /// second, and the case would stop halfway while it opens.
    public func rehearse() async throws {
        let place = rig
        defer {
            rig = place
            step(0)
        }
        for distance in [(rig.home.distance * 0.8 + rig.inside.distance) / 2, rig.inside.distance] {
            rig.current.distance = distance
            step(0)
            _ = try await start(width: 96, height: 60) { try renderAll(to: $0, dt: 0, completed: $1) }.image()
        }
    }

    /// Gives back the finished picture of the Mac and its fans. The next frames bring it back, which nobody sees.
    public func rest() { airPass?.rest() }

    /// How many pixels of a window to draw where memory is short: no more than fit in one of RealityKit's blocks.
    public static func smallSize(for window: CGSize) -> CGSize {
        let size = Enlarger.size(for: (Int(window.width), Int(window.height)), blocks: 1)
        return CGSize(width: size.width, height: size.height)
    }

    // MARK: - Interaction

    public var openness: Float { rig.openness }
    /// Fits the Mac into the part of the view that nothing covers. The first time it's there at once.
    /// - Parameter framing: Where to begin instead, as it was in an earlier `framing`.
    /// - Returns: False if that's how it was already.
    @discardableResult
    public func fit(_ room: StageRoom, from framing: SIMD3<Float>? = nil) -> Bool {
        let isFirst = self.room == nil
        self.room = room
        let changed = fit()
        if isFirst { (rig.lift, rig.shift, rig.backOff) = framing.map { ($0.x, $0.y, $0.z) } ?? (rig.liftGoal, rig.shiftGoal, rig.backOffGoal) }
        return changed
    }

    /// How far up and to the left the Mac sits in the view, and how far away.
    public var framing: SIMD3<Float> { [rig.liftGoal, rig.shiftGoal, rig.backOffGoal] }

    @discardableResult
    private func fit() -> Bool {
        guard let room, room.size.width > room.coveredRight + 1, room.size.height > 1 else { return false }
        let (lift, backOff) = framing(in: room.besideSidebar), shift = Float(room.coveredRight / 2 / room.size.height)
        guard abs(rig.liftGoal - lift) > 0.002 || abs(rig.shiftGoal - shift) > 0.001 || abs(rig.backOffGoal - backOff) > 0.005 else { return false }
        (rig.liftGoal, rig.shiftGoal, rig.backOffGoal) = (lift, shift, backOff)
        return true
    }

    var outline: Outline { builder.outline }

    private func framing(in room: StageRoom) -> (lift: Float, backOff: Float) {
        let size = room.size, isInside = rig.isInside, points = isInside ? outline.core : outline.core + outline.rest
        let rig = rig, pose = isInside ? rig.inside : rig.home

        /// Whether the whole Mac can be seen with this framing, and some space around its name is free.
        func fits(_ framing: (lift: Float, backOff: Float), keepingClear margin: CGSize = .zero) -> Bool {
            var trial = rig
            (trial.current, trial.lift, trial.shift, trial.backOff) = (pose, framing.lift, 0, framing.backOff)
            let seen = trial.extent(of: points, in: size)
            // An open notebook may reach behind the fan control with its wrist rest, where there's nothing to pick.
            let bottom = body.kind == .laptop && isInside ? .infinity : size.height - room.coveredBottom
            let header = CGRect(x: 0, y: 0, width: room.header.maxX + margin.width, height: room.header.maxY + margin.height)
            guard seen.minY >= 0, seen.maxY <= bottom else { return false }
            return !trial.covers(header, with: points, in: size)
        }

        if body.kind == .laptop || !isInside {
            // The home view needs about 63% of the height, in a view 1.4 times as wide as it is tall.
            let top: CGFloat = 90, free = max(size.height - top - room.coveredBottom, 120)
            let usual = (lift: Float((room.coveredBottom - top) / 2 / size.height),
                         backOff: Float(max(1, 0.63 * size.height / free, 1.4 * size.height / size.width)))
            if fits(usual) { return usual }
        }
        // Slim Macs have room beside their name, even with the labels that stick out when open.
        let beside = rig.framing(points, from: pose, within: room.space(besideHeader: true), of: size)
        if fits(beside, keepingClear: CGSize(width: isInside ? 60 : 14, height: 14)) { return beside }
        return rig.framing(points, from: pose, within: room.space(besideHeader: false), of: size)
    }

    /// Whether the Mac lies behind its own name, or is about to.
    public var hidesHeader: Bool {
        guard let room else { return false }
        let next = rig.arrived
        return next.covers(room.header, with: outline.core, in: room.size)
            || !rig.isInside && next.covers(room.header, with: outline.rest, in: room.size)
    }

    public func orbit(dx: Float, dy: Float) { rig.orbit(dx: dx, dy: dy) }
    /// Jumps to an angle in degrees, at a multiple of the usual distance. For pictures.
    public func look(yaw: Float, pitch: Float, distance: Float) { rig.jump(yaw: yaw * .pi / 180, pitch: pitch * .pi / 180, distance: rig.home.distance * distance) }
    /// Puts the camera exactly somewhere, for films. In the app, how open the case is follows from how close you are. Here it doesn't.
    /// - Parameters:
    ///   - distance: A multiple of the usual distance.
    ///   - openness: 0 with the case closed, 1 with it open.
    ///   - depth: What to look at, from 0 for the middle of the Mac to 1 for the middle of its insides.
    ///   - part: A part to look at instead, by as much as `closeness`.
    package func pose(yaw: Float, pitch: Float, distance: Float, openness: Float, depth: Float, part: String? = nil, closeness: Float = 0) {
        var target = rig.home.target + (rig.inside.target - rig.home.target) * depth
        if let part = part.flatMap({ id in builder.parts.first { $0.id == id } }) { target += (part.bounds.center - target) * closeness }
        rig.pose(yaw: yaw * .pi / 180, pitch: pitch * .pi / 180, distance: rig.home.distance * distance, openness: openness, target: target)
    }

    /// Looks straight at a point on the Mac's screen, or from beside it, for films.
    /// - Parameters:
    ///   - point: From the middle of the screen, in multiples of its height.
    ///   - span: How much of the screen's height the view shows.
    package func pose(screen point: SIMD2<Float>, yaw: Float, pitch: Float, span: Float) {
        guard let (target, lean) = builder.screenPoint(point.x, point.y), let screen = body.shell.screen else { return }
        let distance = span * screen[1] * Meshes.mm / 2 / tan(CameraRig.fieldOfView * .pi / 360)
        rig.pose(yaw: yaw * .pi / 180, pitch: pitch * .pi / 180 + lean, distance: distance, openness: 0, target: target)
    }

    /// How far away the view is this many millimetres high, as a multiple of the usual distance.
    package func distance(showing height: Float) -> Float { height * Meshes.mm / 2 / tan(CameraRig.fieldOfView * .pi / 360) / rig.home.distance }

    /// Leaves the picture on the Mac's screen to someone else. See `MacBuilder.lendScreen`.
    package func lendScreen(scale: CGFloat) throws -> (picture: LowLevelTexture, glass: CGImage)? { try builder.lendScreen(scale: scale) }

    /// Waft's own picture for a screen of this size.
    package static func wallpaper(width: Int, height: Int) -> CGImage? { Textures.wallpaper(width: width, height: height) }

    public func fling(vx: Float, vy: Float) { if !reduceMotion { rig.fling(vx: vx, vy: vy) } }
    public func zoom(by factor: Float) { rig.zoom(by: factor); fit() }
    /// Call when someone has finished zooming.
    public func settle(after step: Float? = nil) { rig.settle(after: step); fit() }
    public func goHome() { selection = nil; rig.goHome(); fit() }
    public func goInside() { rig.goInside(); fit() }

    public func focus(on id: String) {
        guard let part = builder.parts.first(where: { $0.id == id }) else { return }
        selection = id
        rig.focus(on: part.bounds.center)
        fit()
    }

    /// The part that shows a group of sensors, if this Mac's model has one.
    public var partIDs: [String] { builder.parts.map(\.id) }

    public func partID(for group: SensorGroup) -> String? {
        builder.parts.first { $0.group == group && !$0.label.isEmpty }?.id
    }

    public func part(at point: CGPoint, in size: CGSize) -> String? {
        guard rig.openness > 0.6 else { return nil }
        let ray = rig.ray(through: SIMD2(Float(point.x), Float(point.y)), in: SIMD2(Float(size.width), Float(size.height)))
        return builder.parts
            .filter { !$0.label.isEmpty }
            .compactMap { part in Self.distance(along: ray, to: part.bounds).map { (part.id, $0) } }
            .min { $0.1 < $1.1 }?.0
    }

    public func labels(in size: CGSize) -> [StageLabel] {
        guard rig.openness > 0.6 else { return [] }
        // This is asked for every frame, and while the camera rests, the answer stays the same.
        if let shownLabels, shownLabels.view == rig.view, shownLabels.size == size { return shownLabels.labels }
        let view = SIMD2(Float(size.width), Float(size.height))
        let labels: [StageLabel] = builder.parts.filter { !$0.label.isEmpty }.compactMap { part in
            guard let point = rig.project(part.anchor, in: view) else { return nil }
            return StageLabel(id: part.id, name: part.label, group: part.group, fan: part.fan,
                              point: CGPoint(x: CGFloat(point.x), y: CGFloat(point.y)))
        }
        shownLabels = (rig.view, size, labels)
        return labels
    }

    private static func distance(along ray: (origin: SIMD3<Float>, direction: SIMD3<Float>), to box: BoundingBox) -> Float? {
        let inverse = 1 / ray.direction
        let a = (box.min - ray.origin) * inverse, b = (box.max - ray.origin) * inverse
        let near = simd_min(a, b).max(), far = simd_max(a, b).min()
        return near <= far && far > 0 ? near : nil
    }
}

extension CGImage {
    /// A picture from pixels in the order the stage draws them. Nil if there are too few or too many.
    public static func stage(_ pixels: Data, width: Int, height: Int) -> CGImage? {
        guard pixels.count == width * height * 4, let space = CGColorSpace(name: CGColorSpace.sRGB), let provider = CGDataProvider(data: pixels as CFData) else { return nil }
        let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue).union(.byteOrder32Little)
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: width * 4, space: space,
                       bitmapInfo: info, provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}

extension MacStage {
    /// How much the renderer has to draw, with the case solid or see-through, whichever is
    /// more. Pieces cost CPU time on every frame, so keep them low.
    public var cost: (pieces: Int, triangles: Int) {
        func add(_ entity: Entity, _ total: (Int, Int)) -> (Int, Int) {
            let parts = entity.components[ModelComponent.self]?.mesh.contents.models.flatMap { Array($0.parts) } ?? []
            let own = (total.0 + parts.count, total.1 + parts.reduce(0) { $0 + ($1.triangleIndices?.count ?? 0) / 3 })
            return entity.children.reduce(own) { add($1, $0) }
        }
        let all = add(builder.root, (0, 0)), cover = add(builder.cover, (0, 0)), open = add(builder.glass, (0, 0)), insides = add(builder.insides, (0, 0))
        let whenOpen = (all.0 - cover.0, all.1 - cover.1), whenClosed = (all.0 - open.0 - insides.0, all.1 - open.1 - insides.1)
        return (max(whenOpen.0, whenClosed.0), max(whenOpen.1, whenClosed.1))
    }
}
