import Foundation
import RealityKit

/// Soft ribbons of air that follow a path. Purely illustrative: the path comes from the
/// body file, the speed and amount from the fan and the colour from the temperature.
///
/// Each flow is one mesh. Its vertices look up colour and strength in one shared texture,
/// so fading, streaks and warmth can all change every frame without touching a material.
@MainActor
final class Airflow {
    private static let strands = 16
    private static let samples = 44

    private struct Strand {
        var side: Float, lift: Float, width: Float, offset: Float, pace: Float, sway: Float
        /// The fan level at which this strand appears.
        var joins: Float
    }

    private struct Vertex {
        var position: SIMD3<Float> = .zero
        var uv: SIMD2<Float> = .zero
    }

    let flow: MacBody.Flow
    let entity = ModelEntity()
    private let mesh: LowLevelMesh
    private let points: [SIMD3<Float>]
    private var strands: [Strand] = []
    private var travelled: Float = 0
    private var time: Float = 0

    init?(flow: MacBody.Flow, seed: UInt64) {
        guard flow.path.count >= 2, flow.path.allSatisfy({ $0.count == 3 }), let look = Textures.air else { return nil }
        let points = Self.resample(flow.path.map { SIMD3($0[0], $0[1], $0[2]) * Meshes.mm }, count: Self.samples)
        // The renderer sorts see-through things by their bounds, so these have to be honest.
        let bounds = points.reduce(BoundingBox()) { $0.union($1) }
        let margin = flow.width * Meshes.mm
        guard let mesh = try? Self.makeMesh(bounds: BoundingBox(min: bounds.min - margin, max: bounds.max + margin)) else { return nil }
        self.flow = flow
        self.mesh = mesh
        self.points = points

        var random = SplitMix(state: seed)
        strands = (0..<Self.strands).map { index in
            // Spread evenly from side to side, then shuffled a little so it doesn't look combed.
            let even = (Float(index) + 0.5) / Float(Self.strands) * 2 - 1
            return Strand(
                side: even + random.next(in: -0.06...0.06), lift: random.next(in: -1...1),
                width: random.next(in: 0.8...2.4), offset: random.next(in: 0...1),
                pace: random.next(in: 0.8...1.2), sway: random.next(in: 0...(2 * .pi)),
                // Neighbours join at different speeds, so a slow fan still fills the whole vent.
                joins: Float((index * 7) % Self.strands) / Float(Self.strands))
        }
        guard let resource = try? MeshResource(from: mesh) else { return nil }
        entity.components.set(ModelComponent(mesh: resource, materials: [MacBuilder.decal(look)]))
        entity.isEnabled = false
    }

    /// - Parameters:
    ///   - level: 0 when the fan is stopped, 1 at full speed.
    ///   - warmth: How hot the leaving air is, from 0 to 1.
    func update(level: Float, warmth: Float, eye: SIMD3<Float>, dt: Float) {
        let isVisible = level > 0.004
        if entity.isEnabled != isVisible { entity.isEnabled = isVisible }
        guard isVisible else { return }
        // Metres per second on the model. Slow enough to follow by eye, even at full speed.
        let isExhaust = flow.role == .exhaust
        travelled += dt * (0.02 + (isExhaust ? 0.24 : 0.15) * level)
        time += dt
        write(level: level, warmth: warmth, eye: eye, isExhaust: isExhaust)
    }

    private func write(level: Float, warmth: Float, eye: SIMD3<Float>, isExhaust: Bool) {
        let halfWidth = flow.width / 2 * Meshes.mm
        let last = Float(Self.samples - 1)
        // The air's own directions at each step along the path, shared by every strand.
        let frames = points.indices.map { index in
            let along = normalize(points[min(index + 1, points.count - 1)] - points[max(index - 1, 0)])
            let across = abs(along.y) > 0.95 ? SIMD3<Float>(1, 0, 0) : normalize(cross(along, [0, 1, 0]))
            return (along: along, across: across, up: cross(across, along))
        }
        mesh.replaceUnsafeMutableBytes(bufferIndex: 0) { raw in
            let vertices = raw.bindMemory(to: Vertex.self)
            var next = 0
            for strand in strands {
                let present = Self.smooth((level * 1.25 + 0.05 - strand.joins) / 0.2) * Self.smooth(level / 0.06)
                for index in 0..<Self.samples {
                    let t = Float(index) / last
                    let frame = frames[index]
                    // Air gathers on its way in and spreads once it's out.
                    let spread = isExhaust ? 0.75 + 0.9 * t * t : 1.7 - 1.05 * Self.smooth(t * 1.1)
                    let loose = isExhaust ? t * t : (1 - t) * (1 - t)
                    let drift = sin(t * 5 + strand.sway + time * 0.7) * loose * 0.16
                    let center = points[index]
                        + frame.across * (strand.side * spread + drift) * halfWidth
                        + frame.up * (strand.lift * (isExhaust ? 0.03 + 0.2 * t : 0.14 * spread) + drift * 0.6) * halfWidth
                    // Long soft streaks running along a faint, steady ribbon.
                    let place = t * 1.6 - travelled * strand.pace * 9 + strand.offset
                    let wave = place - place.rounded(.down)
                    let streak = Self.smooth(wave / 0.7) * Self.smooth((1 - wave) / 0.3)
                    let ends = isExhaust
                        ? Self.smooth(t / 0.10) * Self.smooth((1 - t) / 0.55)
                        : Self.smooth(t / 0.45) * Self.smooth((1 - t) / 0.12)
                    let strength = present * ends * (0.20 + 0.62 * streak) * (0.7 + 0.3 * level)
                    // Air is cool until it has crossed the heatsink.
                    let heat = isExhaust ? 0.02 + (0.45 + 0.53 * warmth) * Self.smooth((t - 0.04) / 0.2) : 0.02

                    let facing = cross(frame.along, eye - center)
                    let size = simd_length(facing)
                    let edge = size > 0.0001 ? facing / size : frame.across
                    let reach = edge * strand.width * (isExhaust ? 1 + 0.9 * t : 1.5 - 0.5 * t) * Meshes.mm
                    vertices[next] = Vertex(position: center - reach, uv: [0.03, heat])
                    vertices[next + 1] = Vertex(position: center, uv: [max(strength, 0.03), heat])
                    vertices[next + 2] = Vertex(position: center + reach, uv: [0.03, heat])
                    next += 3
                }
            }
        }
    }

    private static func smooth(_ value: Float) -> Float {
        let t = min(max(value, 0), 1)
        return t * t * (3 - 2 * t)
    }

    private static func makeMesh(bounds: BoundingBox) throws -> LowLevelMesh {
        var indices: [UInt32] = []
        for strand in 0..<strands {
            for step in 0..<(samples - 1) {
                let a = UInt32((strand * samples + step) * 3), b = a + 3
                for side in 0...1 as ClosedRange<UInt32> {
                    let quad = [a + side, a + side + 1, b + side, b + side + 1]
                    // Both sides, because a ribbon can turn over as it bends.
                    indices += [quad[0], quad[1], quad[3], quad[0], quad[3], quad[2]]
                    indices += [quad[0], quad[3], quad[1], quad[0], quad[2], quad[3]]
                }
            }
        }
        var descriptor = LowLevelMesh.Descriptor()
        descriptor.vertexCapacity = strands * samples * 3
        descriptor.indexCapacity = indices.count
        descriptor.indexType = .uint32
        descriptor.vertexAttributes = [
            .init(semantic: .position, format: .float3, offset: 0),
            .init(semantic: .uv0, format: .float2, offset: MemoryLayout<Vertex>.offset(of: \.uv) ?? 16),
        ]
        descriptor.vertexLayouts = [.init(bufferIndex: 0, bufferStride: MemoryLayout<Vertex>.stride)]
        let mesh = try LowLevelMesh(descriptor: descriptor)
        mesh.replaceUnsafeMutableIndices { raw in raw.copyBytes(from: indices.withUnsafeBytes { Array($0) }) }
        mesh.parts.replaceAll([.init(indexCount: indices.count, topology: .triangle, bounds: bounds)])
        return mesh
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
