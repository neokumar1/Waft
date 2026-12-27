import Foundation
import RealityKit

/// Wisps of air that follow a path. Purely illustrative: the path comes from the
/// body file, the speed from the fan and the colour from the temperature.
@MainActor
final class Airflow {
    private static let count = 84
    private static let samples = 64

    let flow: MacBody.Flow
    let entity = ModelEntity()
    private let instances: LowLevelInstanceData
    private var points: [SIMD3<Float>] = []
    private var length: Float = 0
    private var phase: Float = 0
    private var seeds: [(offset: Float, side: Float, lift: Float, size: Float)] = []
    private var shown: (level: Float, color: SIMD3<Double>)?

    init?(flow: MacBody.Flow, seed: UInt64) {
        guard flow.path.count >= 2, flow.path.allSatisfy({ $0.count == 3 }),
              let mesh = Self.wisp(), let instances = try? LowLevelInstanceData(instanceCount: Self.count)
        else { return nil }
        self.flow = flow
        self.instances = instances
        points = Self.resample(flow.path.map { SIMD3($0[0], $0[1], $0[2]) * Meshes.mm }, count: Self.samples)
        length = zip(points, points.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }

        var generator = SplitMix(state: seed)
        seeds = (0..<Self.count).map { index in
            (offset: (Float(index) + generator.next(in: -0.35...0.35)) / Float(Self.count),
             side: generator.next(in: -1...1), lift: generator.next(in: -1...1), size: generator.next(in: 0.55...1))
        }
        let bounds = points.reduce(BoundingBox()) { $0.union($1) }
        entity.components.set(ModelComponent(mesh: mesh, materials: [UnlitMaterial(color: .clear)]))
        if let component = try? MeshInstancesComponent(
            mesh: mesh, instances: instances,
            bounds: BoundingBox(min: bounds.min - 0.05, max: bounds.max + 0.05)) {
            entity.components.set(component)
        }
        write(level: 0)
    }

    /// - Parameter level: 0 when the fan is stopped, 1 at full speed.
    func update(level: Float, color: SIMD3<Double>, opacity: Float, dt: Float) {
        entity.isEnabled = level > 0.005 && opacity > 0.01
        guard entity.isEnabled else { return }
        // Metres per second on the model. Slow enough to follow by eye, even at full speed.
        phase += dt * (0.02 + 0.16 * level) / max(length, 0.01)
        phase -= phase.rounded(.down)
        write(level: level)
        let strength = opacity * (0.30 + 0.30 * level)
        if shown == nil || abs(shown!.level - strength) > 0.01 || distance(shown!.color, color) > 0.01 {
            shown = (strength, color)
            var material = UnlitMaterial()
            material.color = .init(tint: Materials.color(color))
            material.blending = .transparent(opacity: .init(floatLiteral: strength))
            entity.model?.materials = [material]
        }
    }

    private func write(level: Float) {
        let width = flow.width / 2 * Meshes.mm
        let stretch = 0.9 + 1.3 * level
        instances.replaceMutableTransforms { buffer in
            for index in buffer.indices {
                let seed = seeds[index]
                var t = seed.offset + phase
                t -= t.rounded(.down)
                let position = Float(Self.samples - 1) * t
                let low = min(Int(position), Self.samples - 2)
                let from = points[low], to = points[low + 1]
                let center = from + (to - from) * (position - Float(low))
                let along = normalize(to - from)
                let across = abs(along.y) > 0.95 ? SIMD3<Float>(1, 0, 0) : normalize(cross(along, [0, 1, 0]))
                let up = cross(across, along)
                // Fade in and out by size, because instances share one opacity.
                let fade = sin(t * .pi)
                let size = seed.size * sqrt(max(fade, 0))
                let place = center + across * seed.side * width + up * seed.lift * width * 0.16
                buffer[index] = float4x4(columns: (
                    SIMD4(across * size, 0), SIMD4(up * size, 0),
                    SIMD4(along * size * stretch, 0), SIMD4(place, 1)))
            }
        }
    }

    /// A slim, low detail spindle pointing along z.
    private static var cachedWisp: MeshResource?
    private static func wisp() -> MeshResource? {
        if let cachedWisp { return cachedWisp }
        let sides = 6, rings = 6
        var positions: [SIMD3<Float>] = [], indices: [UInt32] = []
        for ring in 0...rings {
            let t = Float(ring) / Float(rings)
            let radius = 0.0010 * sin(t * .pi)
            for side in 0..<sides {
                let angle = Float(side) / Float(sides) * 2 * .pi
                positions.append([cos(angle) * radius, sin(angle) * radius, (t - 0.5) * 0.024])
            }
        }
        for ring in 0..<rings {
            for side in 0..<sides {
                let a = UInt32(ring * sides + side), b = UInt32(ring * sides + (side + 1) % sides)
                let c = a + UInt32(sides), d = b + UInt32(sides)
                indices += [a, b, d, a, d, c]
            }
        }
        var descriptor = MeshDescriptor(name: "wisp")
        descriptor.positions = MeshBuffer(positions)
        descriptor.primitives = .triangles(indices)
        cachedWisp = try? MeshResource.generate(from: [descriptor])
        return cachedWisp
    }

    /// Evenly spaced points on a smooth curve through the given ones.
    static func resample(_ control: [SIMD3<Float>], count: Int) -> [SIMD3<Float>] {
        func point(_ index: Int) -> SIMD3<Float> { control[min(max(index, 0), control.count - 1)] }
        var fine: [SIMD3<Float>] = []
        for segment in 0..<(control.count - 1) {
            let p0 = point(segment - 1), p1 = point(segment), p2 = point(segment + 1), p3 = point(segment + 2)
            for step in 0..<24 {
                let t = Float(step) / 24
                let a = 2 * p1, b = (p2 - p0) * t
                let c = (2 * p0 - 5 * p1 + 4 * p2 - p3) * t * t
                let d = (3 * p1 - p0 - 3 * p2 + p3) * t * t * t
                fine.append((a + b + c + d) * 0.5)
            }
        }
        fine.append(point(control.count - 1))
        var lengths: [Float] = [0]
        for (a, b) in zip(fine, fine.dropFirst()) { lengths.append(lengths[lengths.count - 1] + distance(a, b)) }
        let total = max(lengths[lengths.count - 1], .leastNonzeroMagnitude)
        var cursor = 0
        return (0..<count).map { index in
            let wanted = total * Float(index) / Float(count - 1)
            while cursor < lengths.count - 2, lengths[cursor + 1] < wanted { cursor += 1 }
            let span = max(lengths[cursor + 1] - lengths[cursor], .leastNonzeroMagnitude)
            return fine[cursor] + (fine[cursor + 1] - fine[cursor]) * min(max((wanted - lengths[cursor]) / span, 0), 1)
        }
    }
}

extension BoundingBox {
    func union(_ point: SIMD3<Float>) -> BoundingBox { union(BoundingBox(min: point, max: point)) }
}

/// Small repeatable random numbers, so a Mac looks the same every time.
struct SplitMix {
    var state: UInt64
    mutating func next(in range: ClosedRange<Float>) -> Float {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        z ^= z >> 31
        return range.lowerBound + Float(z >> 40) / Float(1 << 24) * (range.upperBound - range.lowerBound)
    }
}
