import Foundation
import RealityKit

/// All the air in one Mac.
///
/// RealityKit does some bookkeeping for every mesh that changes, which costs far more than
/// working out the air itself. So every flow shares one mesh, as a part with its own bounds,
/// and nothing is moved unless the camera is.
@MainActor
final class Air {
    let entity = ModelEntity()
    let flows: [Airflow]
    private let mesh: LowLevelMesh
    /// Where each flow's strands start in the mesh.
    let starts: [Int]
    private var shown: [Bool]
    private var eye: SIMD3<Float>?

    init?(_ flows: [Airflow]) {
        let strands = flows.map(\.strandCount)
        guard !flows.isEmpty, let mesh = try? Self.makeMesh(strands: strands.reduce(0, +)), let resource = try? MeshResource(from: mesh) else { return nil }
        self.flows = flows
        self.mesh = mesh
        starts = strands.indices.map { strands[..<$0].reduce(0, +) }
        shown = flows.map { _ in false }
        entity.components.set(ModelComponent(mesh: resource, materials: []))
        entity.isEnabled = false
    }

    func paint(_ material: UnlitMaterial) { entity.model?.materials = [material] }

    /// Draws every flow as it is now, seen from `eye`.
    func update(eye: SIMD3<Float>) {
        let visible = flows.map(\.isVisible)
        if visible != shown {
            shown = visible
            mesh.parts.replaceAll(flows.indices.filter { visible[$0] }.map { index in
                .init(indexOffset: starts[index] * Self.indicesPerStrand * MemoryLayout<UInt32>.stride,
                      indexCount: flows[index].strandCount * Self.indicesPerStrand, topology: .triangle, bounds: flows[index].bounds)
            })
            entity.isEnabled = visible.contains(true)
            self.eye = nil
        }
        guard entity.isEnabled else { return }
        let drawn = zip(flows, starts).filter { $0.0.isVisible }
        if self.eye != eye {
            self.eye = eye
            mesh.replaceUnsafeMutableBytes(bufferIndex: 0) { raw in
                let positions = raw.bindMemory(to: SIMD3<Float>.self)
                for (flow, start) in drawn { flow.place(in: positions, from: start * Airflow.samples * 3, eye: eye) }
            }
        }
        mesh.replaceUnsafeMutableBytes(bufferIndex: 1) { raw in
            let looks = raw.bindMemory(to: SIMD2<Float>.self)
            for (flow, start) in drawn { flow.light(in: looks, from: start * Airflow.samples * 3) }
        }
    }

    private static let indicesPerStrand = (Airflow.samples - 1) * 24

    private static func makeMesh(strands: Int) throws -> LowLevelMesh {
        var indices: [UInt32] = []
        indices.reserveCapacity(strands * indicesPerStrand)
        for strand in 0..<strands {
            for step in 0..<(Airflow.samples - 1) {
                let a = UInt32((strand * Airflow.samples + step) * 3), b = a + 3
                for side in 0...1 as ClosedRange<UInt32> {
                    let quad = [a + side, a + side + 1, b + side, b + side + 1]
                    // Both sides, because a ribbon can turn over as it bends.
                    indices += [quad[0], quad[1], quad[3], quad[0], quad[3], quad[2]]
                    indices += [quad[0], quad[3], quad[1], quad[0], quad[2], quad[3]]
                }
            }
        }
        var descriptor = LowLevelMesh.Descriptor()
        descriptor.vertexCapacity = strands * Airflow.samples * 3
        descriptor.indexCapacity = indices.count
        descriptor.indexType = .uint32
        // Two buffers, because brightness changes on every frame and positions only with the camera.
        descriptor.vertexAttributes = [
            .init(semantic: .position, format: .float3, layoutIndex: 0, offset: 0),
            .init(semantic: .uv0, format: .float2, layoutIndex: 1, offset: 0),
        ]
        descriptor.vertexLayouts = [
            .init(bufferIndex: 0, bufferStride: MemoryLayout<SIMD3<Float>>.stride),
            .init(bufferIndex: 1, bufferStride: MemoryLayout<SIMD2<Float>>.stride),
        ]
        let mesh = try LowLevelMesh(descriptor: descriptor)
        mesh.replaceUnsafeMutableIndices { raw in indices.withUnsafeBytes { raw.copyMemory(from: $0) } }
        return mesh
    }
}

/// Fine strands of moving air, in the manner of Apple's own films: short and dense where air
/// is drawn into a vent, neat and parallel through the machine, wound around each fan, and
/// a fast spray where it leaves. Illustrative: the shapes come from the body file, the speed
/// and amount from the fan and the colour from the temperature.
///
/// The strands never change shape. Only how bright each point is does, and which way the
/// ribbons face.
@MainActor
final class Airflow {
    static let samples = 22
    /// Long streaks running along a faint, steady line.
    static let wavelength: Float = 0.052

    // `AirPass` hands these to the graphics chip as they are, so their order matters.

    struct Strand {
        var length: Float, offset: Float
        /// A multiple of 1/256, so that `Breath.cycles` can start over without a jump.
        var pace: Float
        /// The fan level at which this strand appears.
        var joins: Float
        /// 1 for the wide, faint ones.
        var glow: Float
    }

    /// What stays the same from frame to frame.
    struct Point {
        var place: SIMD3<Float>, along: SIMD3<Float>
        var reach: Float, solid: Float
        /// Warmth of the air here, before and after counting how hot the Mac is.
        var heat: Float, warming: Float
    }

    /// What changes.
    struct Breath {
        var level: Float = 0, warmth: Float = 0, opacity: Float = 1
        /// How far the air has come, in wavelengths. Starts over after 256, to stay precise for weeks.
        var cycles: Float = 0
    }

    let flow: MacBody.Flow
    /// Air that never leaves the machine.
    var isInside: Bool { flow.shape != .slot && flow.shape != .ring }
    /// The renderer sorts see-through things by their bounds, so these have to be honest.
    let bounds: BoundingBox
    let strands: [Strand]
    let points: [Point]
    private(set) var breath = Breath()

    var strandCount: Int { strands.count }
    var isVisible: Bool { breath.level > 0.004 }

    /// - Parameters:
    ///   - clockwise: Which way the fan turns, seen from its inlet.
    ///   - scale: How thick the strands are. Large Macs are seen from further away.
    init?(flow: MacBody.Flow, clockwise: Bool = true, scale: Float = 1, seed: UInt64) {
        var random = SplitMix(state: seed)
        let lines = Self.lines(for: flow, clockwise: clockwise, random: &random)
        guard !lines.isEmpty else { return nil }
        let isExhaust = flow.role == .exhaust, shape = flow.shape ?? .stream
        var strands: [Strand] = [], points: [Point] = []
        for (index, line) in lines.enumerated() {
            let curve = Self.resample(line.map { $0 * Meshes.mm }, count: Self.samples)
            let length = zip(curve, curve.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
            guard length > 0.0001 else { continue }
            // A few wide, faint strands make the glow around the bright ones.
            let isGlow = index % 7 == 3 && shape != .swirl
            let width = (isGlow ? random.next(in: 2.2...3.6) : random.next(in: 0.42...0.85)) * scale
            // Inside the machine some strands pick up warmth before others.
            let tint = random.next(in: 0...1)
            strands.append(Strand(length: length, offset: random.next(in: 0...1), pace: (random.next(in: 0.8...1.25) * 256).rounded() / 256,
                                  joins: random.next(in: 0...0.75), glow: isGlow ? 1 : 0))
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
                case (.stream, true), (.spread, _):
                    // Turns warm as it crosses the heatsink.
                    let crossed = Self.smooth((t - 0.25) / 0.45)
                    solid = Self.smooth(t / 0.12) * Self.smooth((1 - t) / 0.08) * 0.72
                    (heat, warming) = (0.14 + 0.16 * tint + 0.36 * crossed, 0.24 * crossed)
                }
                points.append(Point(place: curve[step], along: along, reach: width * Meshes.mm, solid: solid * (isGlow ? 0.22 : 1),
                                    heat: heat, warming: warming))
            }
        }
        guard !strands.isEmpty else { return nil }
        let tight = points.reduce(BoundingBox()) { $0.union($1.place) }
        bounds = BoundingBox(min: tight.min - 0.004, max: tight.max + 0.004)
        self.flow = flow
        self.strands = strands
        self.points = points
    }

    /// - Parameters:
    ///   - level: 0 when the fan is stopped, 1 at full speed.
    ///   - warmth: How hot the leaving air is, from 0 to 1.
    ///   - opacity: Below 1 while something behind this air is being looked at.
    func update(level: Float, warmth: Float, opacity: Float = 1, dt: Float) {
        (breath.level, breath.warmth, breath.opacity) = (level, warmth, opacity)
        // Metres per second on the model. Slow enough to follow by eye, even at full speed.
        guard isVisible else { return }
        let speed = 0.02 + (flow.role == .exhaust ? 0.20 : 0.13) * level
        breath.cycles = (breath.cycles + dt * speed / Self.wavelength).truncatingRemainder(dividingBy: 256)
    }

    /// Turns the ribbons towards the camera. Each point is three vertices, side by side.
    func place(in positions: UnsafeMutableBufferPointer<SIMD3<Float>>, from start: Int, eye: SIMD3<Float>) {
        for (index, point) in points.enumerated() {
            let facing = cross(point.along, eye - point.place)
            let size = simd_length(facing)
            let reach = size > 0.0001 ? facing * (point.reach / size) : .zero
            let at = start + index * 3
            positions[at] = point.place - reach
            positions[at + 1] = point.place
            positions[at + 2] = point.place + reach
        }
    }

    /// How bright and how warm each point is, which is also where to look in the strand texture.
    func light(in looks: UnsafeMutableBufferPointer<SIMD2<Float>>, from start: Int) {
        let level = breath.level, wavelength = Self.wavelength
        let arriving = Self.smooth(level / 0.06), force = (0.72 + 0.28 * level) * breath.opacity
        let count = Self.samples
        points.withUnsafeBufferPointer { points in
            for (index, strand) in strands.enumerated() {
                let present = Self.smooth((level + 0.12 - strand.joins) / 0.2) * arriving * force
                let first = index * count
                let shift = strand.offset - (breath.cycles * strand.pace).truncatingRemainder(dividingBy: 1)
                let step = strand.length / wavelength / Float(count - 1)
                for sample in 0..<count {
                    let point = points[first + sample]
                    var strength: Float = 0
                    if present > 0.001 {
                        let place = Float(sample) * step + shift
                        let wave = place - place.rounded(.down)
                        let streak = strand.glow > 0 ? 0.7 : Self.smooth(wave / 0.7) * Self.smooth((1 - wave) / 0.3)
                        strength = present * point.solid * (0.42 + 0.58 * streak)
                    }
                    let heat = min(point.heat + point.warming * breath.warmth, 0.98)
                    let at = start + (first + sample) * 3
                    looks[at] = [0.02, heat]
                    looks[at + 1] = [max(strength, 0.02), heat]
                    looks[at + 2] = [0.02, heat]
                }
            }
        }
    }

    // MARK: - Shapes

    /// The curves air follows, in millimetres, in the direction it moves.
    private static func lines(for flow: MacBody.Flow, clockwise: Bool, random: inout SplitMix) -> [[SIMD3<Float>]] {
        func vector(_ list: [Float]?) -> SIMD3<Float>? { list.flatMap { $0.count == 3 ? SIMD3($0[0], $0[1], $0[2]) : nil } }
        let path = flow.path.compactMap(vector)
        guard path.count == flow.path.count, !path.isEmpty else { return [] }
        let isExhaust = flow.role == .exhaust, reach = flow.reach ?? 50, height = flow.height ?? 1

        /// One strand between a point on a vent and the open air around it.
        func outside(_ mouth: SIMD3<Float>, _ out: SIMD3<Float>, _ sideways: SIMD3<Float>) -> [SIMD3<Float>] {
            let far = reach * (0.35 + 0.65 * random.next(in: 0...1))
            // Air arrives from all around but leaves in a jet. It can't come from under the desk,
            // so beside a vent it drifts upwards, and below one it drifts both ways.
            let loose: Float = isExhaust ? 0.16 : 0.42, high: Float = isExhaust ? 0.14 : 0.40
            let isUnder = abs(out.y) > 0.7
            var drift = sideways * random.next(in: -loose...loose)
            drift += (isUnder ? normalize(cross(sideways, out)) : [0, 1, 0]) * random.next(in: (isUnder ? -high : -0.02)...high)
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
            // Which way the vent is tall: upwards on a side, and front to back underneath.
            let tall = abs(out.y) > 0.7 ? normalize(cross(sideways, out)) : SIMD3<Float>(0, 1, 0)
            let count = min(max(Int(length * 2.6), 60), 260)
            return (0..<count).map { index in
                let t = (Float(index) + random.next(in: 0...1)) / Float(count)
                let mouth = path[0] + line * t + tall * random.next(in: -0.5...0.5) * height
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
            // Around the fan's axis, which is upright unless it says otherwise.
            let axis = vector(flow.out).map(normalize) ?? [0, 1, 0]
            var across = SIMD3<Float>(0, 0, 1)
            if abs(axis.x) <= 0.9 { across = normalize(SIMD3<Float>(1, 0, 0) - axis * axis.x) }
            let along = cross(across, axis)
            // All the way round a small inlet, or in from part of a large fan's rim.
            let arc = flow.arc.map { $0.count == 2 ? $0 : [0, 360] }
            let inner = flow.inner ?? radius * 0.5, span = arc.map { ($0[1] - $0[0]) * .pi / 180 } ?? 2 * .pi
            let count = arc == nil ? 40 : min(max(Int(abs(span) * radius * 0.4), 30), 110)
            return (0..<count).map { index in
                var start = (Float(index) + random.next(in: -0.3...0.3)) / Float(count) * span
                if let arc { start = (.pi / 2 - arc[0] * .pi / 180 - start) * (axis.y < 0 ? -1 : 1) }
                let turn = random.next(in: arc == nil ? 1.9...2.6 : 1.3...1.9) * (clockwise ? 1 : -1)
                let rim = radius * random.next(in: 0.86...1)
                return (0...7).map { step in
                    let t = Float(step) / 7
                    // Tightens into the inlet, then drops in.
                    let angle = start + turn * t * (0.7 + 0.3 * t)
                    let r = inner + (rim - inner) * pow(1 - t, 1.5)
                    return path[0] + across * cos(angle) * r + axis * height * (1 - t * t) + along * sin(angle) * r
                }
            }
        case .spread:
            // Flung out of the fan at a slant, straight between the fins, then on to the vent.
            let arc = flow.arc ?? [0, 360]
            guard arc.count == 2, let radius = flow.radius, path.count == 2 else { return [] }
            let span = (arc[1] - arc[0]) * .pi / 180, inner = flow.inner ?? radius * 0.5, end = flow.widthEnd ?? radius
            let count = min(max(Int(abs(span) * radius * 0.7), 30), 120)
            return (0..<count).map { index in
                let angle = arc[0] * .pi / 180 + span * (Float(index) + random.next(in: 0...1)) / Float(count)
                let lift = random.next(in: -0.5...0.5) * height
                return (0...7).map { step in
                    let t = Float(step) / 7, fall = Self.smooth((t - 0.62) / 0.38)
                    let slant = angle - 0.5 * pow(1 - min(t / 0.4, 1), 2)
                    let r = inner + (radius - inner) * min(t / 0.72, 1) + (end - radius) * fall
                    var place = path[0] + (path[1] - path[0]) * fall + SIMD3(sin(slant), 0, cos(slant)) * r
                    place.y += lift * (1 - fall)
                    return place
                }
            }
        case .stream:
            guard path.count >= 2 else { return [] }
            let middle = resample(path, count: 9)
            let count = min(max(Int(max(flow.width, height * 0.8) * 0.8), 20), 80)
            let frames = Self.frames(along: middle)
            return (0..<count).map { index in
                let side = (Float(index) + 0.5 + random.next(in: -0.2...0.2)) / Float(count) - 0.5
                let lift = random.next(in: -0.5...0.5) * height
                return middle.indices.map { step in
                    let t = Float(step) / Float(middle.count - 1)
                    let width = flow.width + ((flow.widthEnd ?? flow.width) - flow.width) * t
                    return middle[step] + frames[step].across * side * width + frames[step].up * lift
                }
            }
        }
    }

    /// Which way is sideways and which is up at each step of a path, turning with it like a duct.
    private static func frames(along path: [SIMD3<Float>]) -> [(across: SIMD3<Float>, up: SIMD3<Float>)] {
        let ways = path.indices.map { normalize(path[min($0 + 1, path.count - 1)] - path[max($0 - 1, 0)]) }
        guard ways.contains(where: { abs($0.y) > 0.8 }) else { return ways.map { (normalize(cross($0, [0, 1, 0])), [0, 1, 0]) } }
        var across = cross(ways[0], [0, 1, 0])
        if abs(ways[0].y) > 0.8 {
            // Going straight up, sideways is out of the plane that the path bends in.
            across = ways.map { cross(ways[0], $0) }.max { length_squared($0) < length_squared($1) } ?? across
            if length(across) < 0.05 { across = [1, 0, 0] }
        }
        return ways.map { way in
            across = normalize(across - way * dot(across, way))
            return (across, cross(across, way))
        }
    }

    private static func smooth(_ value: Float) -> Float {
        let t = min(max(value, 0), 1)
        return t * t * (3 - 2 * t)
    }

    /// Evenly spaced points on a smooth curve through the given ones.
    static func resample(_ control: [SIMD3<Float>], count: Int) -> [SIMD3<Float>] {
        func point(_ index: Int) -> SIMD3<Float> { control[min(max(index, 0), control.count - 1)] }
        var fine: [SIMD3<Float>] = []
        for segment in 0..<(control.count - 1) {
            let p0 = point(segment - 1), p1 = point(segment), p2 = point(segment + 1), p3 = point(segment + 2)
            for step in 0..<24 {
                let t = Float(step) / 24, t2 = t * t, t3 = t2 * t
                // How much each point pulls. One long formula with all of them is too much for older compilers.
                let w0: Float = 2 * t2 - t - t3
                let w1: Float = 2 - 5 * t2 + 3 * t3
                let w2: Float = t + 4 * t2 - 3 * t3
                let w3: Float = t3 - t2
                var sum: SIMD3<Float> = p0 * w0
                sum += p1 * w1
                sum += p2 * w2
                sum += p3 * w3
                fine.append(sum * 0.5)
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
