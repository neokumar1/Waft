import AppKit
import Metal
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

/// The 3D Mac: scene, camera and renderer. Draws into any Metal texture, so the
/// app and the snapshot tool share it.
@MainActor
public final class MacStage {
    public let body: MacBody
    public var reading = StageReading()
    public var selection: String?
    public var reduceMotion = false
    /// Opaque, because translucent wisps don't blend correctly onto a clear background.
    public var background = CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1) {
        didSet { renderer.cameraSettings.colorBackground = .color(background) }
    }
    public internal(set) var rig: CameraRig

    private let renderer: RealityRenderer
    private let camera = PerspectiveCamera()
    private let builder: MacBuilder
    private var flows: [Airflow] = []
    private let heat: ModelEntity?
    private var shownHeat: (Double, Float)?
    private var levels: [Int: Float] = [:]

    public init(body: MacBody, finish: Finish, chip: String, fanCount: Int) async throws {
        self.body = body
        renderer = try RealityRenderer()
        builder = MacBuilder(body: body, finish: finish, chip: chip, fanCount: fanCount)
        await builder.build()

        let shell = body.shell
        let isLaptop = body.kind == .laptop
        let height = isLaptop ? shell.depth * 0.62 : shell.height
        let radius = sqrt(shell.width * shell.width + shell.depth * shell.depth + height * height) / 2 * Meshes.mm
        let degrees = Float.pi / 180
        let fit = radius / tan(CameraRig.fieldOfView * degrees / 2)
        rig = CameraRig(
            home: .init(yaw: body.outside.yaw * degrees, pitch: body.outside.pitch * degrees, distance: fit * 1.02,
                        target: SIMD3(0, height * (isLaptop ? 0.44 : 0.47), isLaptop ? -shell.depth * 0.12 : 0) * Meshes.mm),
            inside: .init(yaw: body.inside.yaw * degrees, pitch: body.inside.pitch * degrees, distance: fit * 0.72,
                          target: Self.interiorCenter(body)))

        // Fanless Macs warm up as a whole instead of moving air.
        if fanCount == 0, let texture = Textures.halo {
            let plane = ModelEntity(mesh: .generatePlane(width: shell.width * 0.9 * Meshes.mm, depth: shell.depth * 0.9 * Meshes.mm),
                                    materials: [MacBuilder.decal(texture, opacity: 0)])
            builder.root.addChild(plane.placed(0, shell.height - (shell.lid ?? 0) + 0.9, -shell.depth * 0.2))
            heat = plane
        } else {
            heat = nil
        }
        for (index, flow) in body.flows.enumerated() where (flow.fan ?? 0) < fanCount {
            guard let airflow = Airflow(flow: flow, seed: UInt64(index + 1)) else { continue }
            builder.root.addChild(airflow.entity)
            flows.append(airflow)
        }

        renderer.entities.append(builder.root)
        camera.camera.fieldOfViewInDegrees = CameraRig.fieldOfView
        camera.camera.near = 0.01
        renderer.entities.append(camera)
        renderer.activeCamera = camera
        renderer.cameraSettings.isToneMappingEnabled = false
        renderer.cameraSettings.antialiasing = .multisample4X
        if let studio = Textures.studio() {
            renderer.lighting.resource = try await EnvironmentResource(equirectangular: studio)
            renderer.lighting.intensityExponent = -0.45
        }
        let sun = DirectionalLight()
        sun.light.intensity = 700
        sun.look(at: .zero, from: [-0.5, 1.2, 0.8], relativeTo: nil)
        renderer.entities.append(sun)
        _ = step(0)
    }

    private static func interiorCenter(_ body: MacBody) -> SIMD3<Float> {
        guard let chip = body.parts.first(where: { $0.kind == .chip }), chip.at.count == 3 else { return .zero }
        // Between the chip and the middle of the case, so both stay in view.
        let middle = SIMD3<Float>(0, body.kind == .laptop ? 4 : body.shell.height * 0.42, 0)
        return (SIMD3(chip.at[0], chip.at[1], chip.at[2]) * 0.4 + middle * 0.6) * Meshes.mm
    }

    // MARK: - Frame

    /// Advances the scene. Returns false when nothing is moving, so drawing can stop.
    @discardableResult
    public func step(_ dt: Float) -> Bool {
        var isMoving = rig.step(dt, animated: !reduceMotion)
        let open = rig.openness

        // Lift the case away while fading it out.
        let travel = Float(body.kind == .laptop ? 60 : body.kind == .display ? 90 : body.shell.height * 0.7) * Meshes.mm
        builder.cover.position = switch body.cover {
        case .top: [0, open * travel, 0]
        case .back: [0, 0, -open * travel]
        case .side: [open * travel, 0, 0]
        }
        builder.cover.isEnabled = open < 0.995
        if open > 0 {
            builder.cover.components.set(OpacityComponent(opacity: 1 - open))
        } else {
            builder.cover.components.remove(OpacityComponent.self)
        }

        for part in builder.parts {
            part.tint(part.group.flatMap { reading.temperatures[$0] }, selected: part.id == selection)
        }
        isMoving = spinFans(dt) || isMoving
        isMoving = moveAir(dt, open: open) || isMoving
        warmCase(open: open)

        camera.look(at: rig.current.target, from: rig.position, relativeTo: nil)
        return isMoving
    }

    private func spinFans(_ dt: Float) -> Bool {
        var isSpinning = false
        for fan in builder.fans {
            guard let state = reading.fans.first(where: { $0.id == fan.index }) else { continue }
            let rpm = Float(state.rpm)
            // Real speeds would strobe on screen, so turn 40 times slower than the hardware.
            if rpm > 1, !reduceMotion {
                fan.angle -= rpm / 60 * 2 * .pi / 40 * dt
                fan.angle.formTruncatingRemainder(dividingBy: 2 * .pi)
                fan.rotor.orientation = simd_quatf(angle: fan.angle, axis: [0, 1, 0])
                isSpinning = true
            }
            let blur = min(max(rpm / Float(max(state.maximum, 1)), 0), 1) * 0.45
            let bucket = (blur * 40).rounded() / 40
            if levels[fan.index] != bucket {
                levels[fan.index] = bucket
                var material = UnlitMaterial()
                material.color = .init(tint: NSColor(white: 0.55, alpha: 1))
                material.blending = .transparent(opacity: .init(floatLiteral: bucket))
                fan.blur.isEnabled = bucket > 0.02
                fan.blur.model?.materials = [material]
            }
        }
        return isSpinning
    }

    private func moveAir(_ dt: Float, open: Float) -> Bool {
        var isFlowing = false
        let chip = max(reading.temperatures[.cpu] ?? 40, reading.temperatures[.gpu] ?? 40)
        // Air leaves cooler than the chip, and warmer the harder the Mac is working.
        let load = min(max((reading.watts ?? 15) / 90, 0), 1)
        let exhaust = 30 + (chip - 30) * (0.62 + 0.3 * load)
        for airflow in flows {
            guard let fan = reading.fans.first(where: { $0.id == airflow.flow.fan ?? 0 }) else { continue }
            let level = Float(min(max(fan.rpm / max(fan.maximum, 1), 0), 1))
            let color = Thermal.rgb(airflow.flow.role == .intake ? 24 : exhaust)
            airflow.update(level: level, color: color, opacity: 1, dt: reduceMotion ? 0 : dt)
            if level > 0.005, !reduceMotion { isFlowing = true }
        }
        return isFlowing
    }

    private func warmCase(open: Float) {
        guard let heat, let texture = Textures.halo else { return }
        let chip = max(reading.temperatures[.cpu] ?? 30, reading.temperatures[.gpu] ?? 30)
        let strength = Float(min(max((chip - 35) / 60, 0), 1)) * 0.55 * (1 - open)
        if let shownHeat, abs(shownHeat.0 - chip) < 0.5, abs(shownHeat.1 - strength) < 0.01 { return }
        shownHeat = (chip, strength)
        var material = MacBuilder.decal(texture, opacity: strength)
        material.color = .init(tint: Materials.color(Thermal.rgb(chip)), texture: .init(texture))
        heat.model?.materials = [material]
        heat.isEnabled = strength > 0.01
    }

    public func render(to texture: any MTLTexture, dt: TimeInterval, completed: (@Sendable () -> Void)? = nil) throws {
        let output = try RealityRenderer.CameraOutput(.singleProjection(colorTexture: texture))
        try renderer.updateAndRender(deltaTime: dt, cameraOutput: output, onComplete: { _ in completed?() })
    }

    // MARK: - Interaction

    public var openness: Float { rig.openness }
    public func orbit(dx: Float, dy: Float) { rig.orbit(dx: dx, dy: dy) }
    public func fling(vx: Float, vy: Float) { if !reduceMotion { rig.fling(vx: vx, vy: vy) } }
    public func zoom(by factor: Float) { rig.zoom(by: factor) }
    public func goHome() { selection = nil; rig.goHome() }
    public func goInside() { rig.goInside() }

    public func focus(on id: String) {
        guard let part = builder.parts.first(where: { $0.id == id }) else { return }
        selection = id
        rig.focus(on: part.bounds.center)
    }

    /// The part that shows a group of sensors, if this Mac's model has one.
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
        let view = SIMD2(Float(size.width), Float(size.height))
        return builder.parts.filter { !$0.label.isEmpty }.compactMap { part in
            guard let point = rig.project(part.anchor, in: view) else { return nil }
            return StageLabel(id: part.id, name: part.label, group: part.group, fan: part.fan,
                              point: CGPoint(x: CGFloat(point.x), y: CGFloat(point.y)))
        }
    }

    private static func distance(along ray: (origin: SIMD3<Float>, direction: SIMD3<Float>), to box: BoundingBox) -> Float? {
        let inverse = 1 / ray.direction
        let a = (box.min - ray.origin) * inverse, b = (box.max - ray.origin) * inverse
        let near = simd_min(a, b).max(), far = simd_max(a, b).min()
        return near <= far && far > 0 ? near : nil
    }
}
