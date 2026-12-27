import Foundation
import RealityKit

/// Fine strands of moving air, in the manner of Apple's own films: short and dense where air
/// is drawn into a vent, neat and parallel through the machine, wound around each fan, and
/// a fast spray where it leaves. Illustrative: the shapes come from the body file, the speed
/// and amount from the fan and the colour from the temperature.
///
/// Each flow is one mesh. Its strands never change shape, so a frame only has to update
/// how bright each point is and turn the ribbons towards the camera.
@MainActor
final class Airflow {
    static let samples = 22

    private struct Strand {
        var length: Float, offset: Float, pace: Float
        /// The fan level at which this strand appears.
        var joins: Float
        var isGlow: Bool
    }

    /// What stays the same from frame to frame.
    private struct Point {
        var place: SIMD3<Float>, along: SIMD3<Float>
        var reach: Float, solid: Float
        /// Warmth of the air here, before and after counting how hot the Mac is.
        var heat: Float, warming: Float
    }

    private struct Vertex {
        var position: SIMD3<Float> = .zero
        var uv: SIMD2<Float> = .zero
    }

    let flow: MacBody.Flow
    /// Air that never leaves the machine.
    var isInside: Bool { flow.shape == .stream || flow.shape == .swirl }
    let entity = ModelEntity()
    private let mesh: LowLevelMesh
    private let strands: [Strand]
    private let points: [Point]
    private var travelled: Float = 0

    init?(flow: MacBody.Flow, seed: UInt64) {
        var random = SplitMix(state: seed)
        let lines = Self.lines(for: flow, random: &random)
        guard !lines.isEmpty else { return nil }
        let isExhaust = flow.role == .exhaust, shape = flow.shape ?? .stream
        var strands: [Strand] = [], points: [Point] = []
        for (index, line) in lines.enumerated() {
            let curve = Self.resample(line.map { $0 * Meshes.mm }, count: Self.samples)
            let length = zip(curve, curve.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
            guard length > 0.0001 else { continue }
            // A few wide, faint strands make the glow around the bright ones.
            let isGlow = index % 7 == 3 && shape != .swirl
            let width = isGlow ? random.next(in: 2.2...3.6) : random.next(in: 0.42...0.85)
            // Inside the machine some strands pick up warmth before others.
            let tint = random.next(in: 0...1)
            strands.append(Strand(length: length, offset: random.next(in: 0...1), pace: random.next(in: 0.8...1.25),
                                  joins: random.next(in: 0...0.75), isGlow: isGlow))
            for step in curve.indices {
                let t = Float(step) / Float(curve.count - 1)
                let along = normalize(curve[min(step + 1, curve.count - 1)] - curve[max(step - 1, 0)])
                let solid: Float, heat: Float, warming: Float
                switch (shape, isExhaust) {
                case (.slot, false), (.ring, false):
                    // Brightest right at the holes.
                    solid = pow(t, 1.5) * Self.smooth((1 - t) / 0.04)
                    (heat, warming) = (0.04 * tint, 0)
                case (.slot, true), (.ring, true):
                    solid = Self.smooth(t / 0.03) * pow(1 - t, 1.25)
                    (heat, warming) = (0.62 + 0.12 * tint, 0.26)
                case (.swirl, _):
                    solid = Self.smooth(t / 0.22) * Self.smooth((1 - t) / 0.06) * 0.8
                    (heat, warming) = ((tint > 0.55 ? 0.42 : 0.10) * t + 0.05 * tint, 0)
                case (.stream, false):
                    solid = Self.smooth(t / 0.12) * Self.smooth((1 - t) / 0.16) * 0.62
                    (heat, warming) = ((tint > 0.6 ? 0.40 : 0.08) * Self.smooth(t * 1.2), 0)
                case (.stream, true):
                    // Turns warm as it crosses the heatsink.
                    let crossed = Self.smooth((t - 0.25) / 0.45)
                    solid = Self.smooth(t / 0.12) * Self.smooth((1 - t) / 0.08) * 0.72
                    (heat, warming) = (0.14 + 0.16 * tint + 0.36 * crossed, 0.24 * crossed)
                }
                points.append(Point(place: curve[step], along: along, reach: width * Meshes.mm, solid: solid * (isGlow ? 0.22 : 1),
                                    heat: heat, warming: warming))
            }
        }
        // The renderer sorts see-through things by their bounds, so these have to be honest.
        var bounds = points.reduce(BoundingBox()) { $0.union($1.place) }
        bounds = BoundingBox(min: bounds.min - 0.004, max: bounds.max + 0.004)
        guard !strands.isEmpty, let mesh = try? Self.makeMesh(strands: strands.count, bounds: bounds),
              let resource = try? MeshResource(from: mesh) else { return nil }
        self.flow = flow
        self.mesh = mesh
        self.strands = strands
        self.points = points
        entity.components.set(ModelComponent(mesh: resource, materials: []))
        entity.isEnabled = false
    }

    func paint(_ material: UnlitMaterial) { entity.model?.materials = [material] }

    /// - Parameters:
    ///   - level: 0 when the fan is stopped, 1 at full speed.
    ///   - warmth: How hot the leaving air is, from 0 to 1.
    func update(level: Float, warmth: Float, eye: SIMD3<Float>, dt: Float) {
        let isVisible = level > 0.004
        if entity.isEnabled != isVisible { entity.isEnabled = isVisible }
        guard isVisible else { return }
        // Metres per second on the model. Slow enough to follow by eye, even at full speed.
        travelled += dt * (0.02 + (flow.role == .exhaust ? 0.20 : 0.13) * level)
        // Long streaks running along a faint, steady line.
        let wavelength: Float = 0.052
        let arriving = Self.smooth(level / 0.06), force = 0.72 + 0.28 * level
        let count = Self.samples
        points.withUnsafeBufferPointer { points in
            mesh.replaceUnsafeMutableBytes(bufferIndex: 0) { raw in
                let vertices = raw.bindMemory(to: Vertex.self)
                for (index, strand) in strands.enumerated() {
                    let present = Self.smooth((level + 0.12 - strand.joins) / 0.2) * arriving * force
                    let start = index * count
                    let shift = strand.offset - travelled * strand.pace / wavelength
                    let step = strand.length / wavelength / Float(count - 1)
                    for sample in 0..<count {
                        let point = points[start + sample]
                        var strength: Float = 0
                        if present > 0.001 {
                            let place = Float(sample) * step + shift
                            let wave = place - place.rounded(.down)
                            let streak = strand.isGlow ? 0.7 : Self.smooth(wave / 0.7) * Self.smooth((1 - wave) / 0.3)
                            strength = present * point.solid * (0.42 + 0.58 * streak)
                        }
                        let facing = cross(point.along, eye - point.place)
                        let size = simd_length(facing)
                        let reach = size > 0.0001 ? facing * (point.reach / size) : .zero
                        let heat = min(point.heat + point.warming * warmth, 0.98)
                        let at = (start + sample) * 3
                        vertices[at] = Vertex(position: point.place - reach, uv: [0.02, heat])
                        vertices[at + 1] = Vertex(position: point.place, uv: [max(strength, 0.02), heat])
                        vertices[at + 2] = Vertex(position: point.place + reach, uv: [0.02, heat])
                    }
                }
            }
        }
    }

    // MARK: - Shapes

    /// The curves air follows, in millimetres, in the direction it moves.
    private static func lines(for flow: MacBody.Flow, random: inout SplitMix) -> [[SIMD3<Float>]] {
        func vector(_ list: [Float]?) -> SIMD3<Float>? { list.flatMap { $0.count == 3 ? SIMD3($0[0], $0[1], $0[2]) : nil } }
        let path = flow.path.compactMap(vector)
        guard path.count == flow.path.count, !path.isEmpty else { return [] }
        let isExhaust = flow.role == .exhaust, reach = flow.reach ?? 50, height = flow.height ?? 1

        /// One strand between a point on a vent and the open air around it.
        func outside(_ mouth: SIMD3<Float>, _ out: SIMD3<Float>, _ sideways: SIMD3<Float>) -> [SIMD3<Float>] {
            let far = reach * (0.35 + 0.65 * random.next(in: 0...1))
            // Air arrives from all around but leaves in a jet.
            let loose: Float = isExhaust ? 0.16 : 0.42
            let drift = sideways * random.next(in: -loose...loose) + [0, random.next(in: -0.02...(isExhaust ? 0.14 : 0.40)), 0]
            var end = mouth + out * far + drift * far
            end.y = max(end.y, 1)
            var middle = mouth + out * far * 0.42 + drift * far * 0.22
            middle.y = max(middle.y, 1)
            return isExhaust ? [mouth, middle, end] : [end, middle, mouth]
        }

        switch flow.shape ?? .stream {
        case .slot:
            guard path.count == 2, let direction = vector(flow.out) else { return [] }
            let out = normalize(direction), line = path[1] - path[0], length = simd_length(line)
            let sideways = line / max(length, 0.001)
            let count = min(max(Int(length * 2.6), 60), 260)
            return (0..<count).map { index in
                let t = (Float(index) + random.next(in: 0...1)) / Float(count)
                let mouth = path[0] + line * t + [0, random.next(in: -0.5...0.5) * height, 0]
                // The ends of a vent reach further out to the sides than its middle.
                let splay = sideways * (t * 2 - 1) * (flow.splay ?? 0.3)
                return outside(mouth, normalize(out + splay), sideways)
            }
        case .ring:
            let arc = flow.arc ?? [0, 360]
            guard arc.count == 2, let radius = flow.radius else { return [] }
            let span = (arc[1] - arc[0]) * .pi / 180
            let count = min(max(Int(abs(span) * radius * 1.1), 60), 520)
            return (0..<count).map { index in
                let angle = arc[0] * .pi / 180 + span * (Float(index) + random.next(in: 0...1)) / Float(count)
                let out = SIMD3<Float>(sin(angle), 0, cos(angle))
                let mouth = path[0] + out * radius + [0, random.next(in: -0.5...0.5) * height, 0]
                return outside(mouth, normalize(out + [0, flow.out?[1] ?? 0, 0]), [cos(angle), 0, -sin(angle)])
            }
        case .swirl:
            guard let radius = flow.radius else { return [] }
            let count = 40, inner = (flow.inner ?? radius * 0.5)
            return (0..<count).map { index in
                let start = (Float(index) + random.next(in: -0.3...0.3)) / Float(count) * 2 * .pi
                let turn = random.next(in: 1.9...2.6), rim = radius * random.next(in: 0.86...1)
                return (0...7).map { step in
                    let t = Float(step) / 7
                    // Tightens into the inlet, then drops in.
                    let angle = start + turn * t * (0.7 + 0.3 * t)
                    let r = inner + (rim - inner) * pow(1 - t, 1.5)
                    return path[0] + [cos(angle) * r, height * (1 - t * t), sin(angle) * r]
                }
            }
        case .stream:
            guard path.count >= 2 else { return [] }
            let middle = resample(path, count: 9)
            let count = min(max(Int(flow.width * 0.8), 20), 80)
            return (0..<count).map { index in
                let side = (Float(index) + 0.5 + random.next(in: -0.2...0.2)) / Float(count) - 0.5
                let lift = random.next(in: -0.5...0.5) * height
                return middle.indices.map { step in
                    let along = normalize(middle[min(step + 1, middle.count - 1)] - middle[max(step - 1, 0)])
                    let across = abs(along.y) > 0.95 ? SIMD3<Float>(1, 0, 0) : normalize(cross(along, [0, 1, 0]))
                    let t = Float(step) / Float(middle.count - 1)
                    let width = flow.width + ((flow.widthEnd ?? flow.width) - flow.width) * t
                    return middle[step] + across * side * width + [0, lift, 0]
                }
            }
        }
    }

    private static func smooth(_ value: Float) -> Float {
        let t = min(max(value, 0), 1)
        return t * t * (3 - 2 * t)
    }

    private static func makeMesh(strands: Int, bounds: BoundingBox) throws -> LowLevelMesh {
        var indices: [UInt32] = []
        indices.reserveCapacity(strands * (samples - 1) * 24)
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
