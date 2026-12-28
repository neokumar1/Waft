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

/// One stretch of a bundle of moving air: the part in the room, or the part inside the Mac. Together they
/// make strands that run unbroken from the room into a fan, or from a fan out into the room.
///
/// Every Mac breathes the same way, in the manner of Apple's own films. A body file only says where
/// the air goes. The rules here decide how it looks:
///
/// - Cool air arrives in a gentle curve, crosses the parts and winds into the fan the way it turns.
///   Warm air unwinds from the fan and leaves nearly straight.
/// - Colour is only ever temperature: blue for the room's air, violet once it's warm, red when it's hot.
///   Air warms up where it passes a warm part.
/// - The number of strands and their pace are only ever the fan's speed.
/// - Thickness, spacing and reach are measured against the Mac, so they look the same on every one.
///
/// The strands never change shape. Only how bright each point is does, and which way the ribbons face.
@MainActor
final class Airflow {
    static let samples = 64

    // `AirPass` hands these to the graphics chip as they are, so their order matters.

    struct Strand {
        /// How many streaks fit on it.
        var length: Float
        var offset: Float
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
        /// How many streaks have gone by. Starts over after 256, to stay precise for weeks.
        var cycles: Float = 0
    }

    let fan: Int
    /// Air within the case.
    let isInside: Bool
    /// The renderer sorts see-through things by their bounds, so these have to be honest.
    let bounds: BoundingBox
    let strands: [Strand]
    let points: [Point]
    private(set) var breath = Breath()

    var strandCount: Int { strands.count }
    var isVisible: Bool { breath.level > 0.004 }

    private init?(fan: Int, isInside: Bool, strands: [Strand], points: [Point]) {
        guard let first = points.first else { return nil }
        let tight = points.reduce(BoundingBox(min: first.place, max: first.place)) { $0.union($1.place) }
        bounds = BoundingBox(min: tight.min - 0.004, max: tight.max + 0.004)
        (self.fan, self.isInside, self.strands, self.points) = (fan, isInside, strands, points)
    }

    /// - Parameters:
    ///   - level: 0 when the fan is stopped, 1 at full speed.
    ///   - warmth: How hot the leaving air is, from 0 to 1.
    ///   - opacity: Below 1 while something behind this air is being looked at.
    func update(level: Float, warmth: Float, opacity: Float = 1, dt: Float) {
        (breath.level, breath.warmth, breath.opacity) = (level, warmth, opacity)
        guard isVisible else { return }
        // Streaks a second. Slow enough to follow by eye, even at full speed.
        breath.cycles = (breath.cycles + dt * (0.4 + 3.2 * level)).truncatingRemainder(dividingBy: 256)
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
        let level = breath.level
        let arriving = Self.smooth(level / 0.06), force = (0.72 + 0.28 * level) * breath.opacity
        let count = Self.samples
        points.withUnsafeBufferPointer { points in
            for (index, strand) in strands.enumerated() {
                let present = Self.smooth((level + 0.12 - strand.joins) / 0.2) * arriving * force
                let first = index * count
                let shift = strand.offset - (breath.cycles * strand.pace).truncatingRemainder(dividingBy: 1)
                let step = strand.length / Float(count - 1)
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

    // MARK: - One design for every Mac

    /// Millimetres on a Mac the size of a 16-inch MacBook Pro. Everything grows and shrinks with the Mac.
    enum Style {
        static let spacing: Float = 3.6
        /// From the middle of a strand to its edge, and the same for the glow around some of them.
        static let ribbon: ClosedRange<Float> = 0.85...1.15, glow: Float = 4.2
        static let streak: Float = 52
        /// Air doesn't turn on the spot. It takes about this long over a corner.
        static let bend: Float = 9
        /// How far into the room the air can be seen.
        static let arriving: Float = 88, leaving: Float = 128
        /// The colour of air within the fan and after the fins: on a cool Mac, and how much more on a hot one.
        static let mixed = SIMD2<Float>(0.12, 0.30), spent = SIMD2<Float>(0.34, 0.62)
    }

    /// All the air of a Mac.
    static func bundles(in body: MacBody) -> [Airflow] {
        // The camera keeps every Mac about as large as the others, so the air has to grow and shrink with it.
        let size = body.radius / 230
        return body.flows.enumerated().flatMap { index, flow in bundle(flow, in: body, size: size, seed: UInt64(index + 1)) }
    }

    /// Both stretches of a bundle, the one in the room first.
    /// - Parameter size: How large the Mac is, next to a 16-inch MacBook Pro.
    private static func bundle(_ flow: MacBody.Flow, in body: MacBody, size: Float, seed: UInt64) -> [Airflow] {
        let gates = flow.path.compactMap(Gate.init)
        guard gates.count == flow.path.count, gates.count > 1, let part = body.parts.first(where: { $0.kind.isFan && $0.fan == flow.fan }) else { return [] }
        let isExhaust = flow.role == .exhaust, wheel = Wheel(part, in: body)
        // Always from the opening inwards. An exhaust is turned round at the end.
        let inwards = isExhaust ? gates.reversed() : gates, opening = inwards[0]
        let out = flow.out.flatMap(vector).map(normalize)
        let warm = body.parts.filter { $0.group == .cpu || $0.kind == .fins }.map { Warmth($0, in: body, margin: 9 * size) }
        let chip = body.parts.filter { $0.kind == .chip }.map { Warmth($0, in: body, margin: 9 * size) }

        // As many strands as fit across, and more where the opening is tall as well.
        let across = max(opening.length, opening.height), tall = min(opening.length, opening.height)
        let count = min(max(Int((across / (Style.spacing * size) * (1 + 1.5 * tall / max(across, 1))).rounded()), 5), 110)
        var random = SplitMix(state: seed)
        let ends = (inwards.last ?? opening).ends.map(wheel.flat)
        var room = Stretch(), inside = Stretch()
        for index in 0..<count {
            let isGlow = index % 4 == 1
            // Spread evenly, whatever the number: each new strand lands in the widest gap.
            let layer = (Float(index) * 0.618_034 + 0.31).truncatingRemainder(dividingBy: 1), order = (Float(index) * 0.754_878 + 0.17).truncatingRemainder(dividingBy: 1)
            let s = (Float(index) + 0.5 + random.next(in: -0.12...0.12)) / Float(count)
            let way = inwards.indices.map { step in
                // An opening is as flat as the case around it, however the air comes to it.
                inwards[step].place(s, layer: layer - 0.5, towards: step == 0 ? -(out ?? .zero) : inwards[min(step + 1, inwards.count - 1)].middle - inwards[step - 1].middle)
            }

            // In the room.
            let mouth = way[0], away = out ?? opening.outwards(s)
            // Counted from the edge of the Mac, because some openings are underneath it.
            let far = (isExhaust ? Style.leaving : Style.arriving) * size * (0.62 + 0.38 * order) + (opening.isRound ? covered(mouth, towards: away, by: body.shell) : 0)
            // Air comes from all around but leaves in a jet. Beside a vent it can't come from under the desk.
            var drift = opening.sideways(s) * (s * 2 - 1) * (isExhaust ? 0.10 : 0.34)
            drift += (abs(away.y) > 0.7 ? [0, 0, 1] : [0, 1, 0]) * (isExhaust ? 0.10 * (layer - 0.3) : 0.30 * (layer - 0.12))
            var end = mouth + (away + drift) * far, middle = mouth + (away + drift * 0.45) * far * 0.45
            (end.y, middle.y) = (max(end.y, 1), max(middle.y, 1))

            // Within the Mac: along the gates, and around the fan unless the air goes straight through.
            var control = [end, middle] + way, ring: [SIMD3<Float>] = []
            if !wheel.isOpen {
                (ring, _) = wheel.wind(to: way[way.count - 1], among: opening.isRound ? nil : ends, share: order, isLeaving: isExhaust)
                ring.first.map { control.append($0) }
            }
            // The curve has 24 steps from one control point to the next, and the opening is the third.
            let rough = smoothed(control), before = length(Array(rough[0...48])), all = length(rough) + length(ring)
            let count = max(Int(all / (Style.bend / 3 * size)), 12), cut = min(max(Int((before / all * Float(count - 1)).rounded()), 1), count - 2)
            // On the desk, not through it.
            let line = relaxed(evenly(rough + ring.dropFirst(), count: count)).map { SIMD3($0.x, max($0.y, 0.8), $0.z) }
            var pieces = [Array(line[0...cut]), Array(line[cut...])]
            // Both stretches face the same way where they meet.
            let across = normalize(line[cut + 1] - line[cut - 1]) * (isExhaust ? -1 : 1)
            let winding = ring.isEmpty ? 0 : length(ring) / max(length(pieces[1]), 0.001)
            if isExhaust { pieces = pieces.map { $0.reversed() } }

            let pace = (random.next(in: 0.85...1.15) * 256).rounded() / 256
            var strand = Strand(length: 0, offset: random.next(in: 0...1), pace: pace, joins: order * 0.75, glow: isGlow ? 1 : 0)
            let reach = (isGlow ? Style.glow : random.next(in: Style.ribbon)) * size * Meshes.mm, dim: Float = isGlow ? 0.2 : 1
            // In the order the air moves, so its streaks run on from one stretch into the other.
            for isRoom in isExhaust ? [false, true] : [true, false] {
                let curve = resample(pieces[isRoom ? 0 : 1], count: samples)
                strand.length = length(curve) / (Style.streak * size)
                var passed = 0, exposure: [Float] = []
                for point in curve {
                    if (isExhaust ? warm : chip).contains(where: { $0.reaches(point) }) { passed += 1 }
                    exposure.append(Float(passed))
                }
                for step in curve.indices {
                    let t = Float(step) / Float(samples - 1)
                    let isOpening = step == (isRoom == isExhaust ? 0 : samples - 1)
                    let along = isOpening ? across : normalize(curve[min(step + 1, samples - 1)] - curve[max(step - 1, 0)])
                    let solid: Float, warmth: SIMD2<Float>
                    switch (isRoom, isExhaust) {
                    case (true, false):
                        solid = smooth(t / 0.9)
                        warmth = [0.03 * layer, 0]
                    case (true, true):
                        solid = pow(1 - t, 1.2)
                        warmth = Self.spent(passes: warm, by: pieces[1])
                    case (false, false):
                        // Crossing the chip warms it, and in the fan it mixes with the rest.
                        let crossed = min(exposure[step] * strand.length * Style.streak * size / Float(samples) / 40, 1)
                        let mixing = winding > 0 ? smooth((t - 1 + winding) / winding) : 0
                        solid = winding > 0 ? smooth((1 - t) / min(winding * 0.45, 0.3)) : 1
                        warmth = [0.03 * layer, 0] * (1 - mixing) + simd_max([0.04, 0.42] * crossed, Style.mixed * mixing)
                    case (false, true):
                        let all = exposure[samples - 1]
                        let gained = all > 0 ? exposure[step] / all : t
                        solid = winding > 0 ? smooth(t / min(winding * 0.6, 0.3)) : 1
                        warmth = Style.mixed + (Self.spent(passes: warm, by: pieces[1]) - Style.mixed) * smooth(gained)
                    }
                    let point = Point(place: curve[step] * Meshes.mm, along: along, reach: reach, solid: solid * dim, heat: warmth.x, warming: warmth.y)
                    if isRoom { room.points.append(point) } else { inside.points.append(point) }
                }
                if isRoom { room.strands.append(strand) } else { inside.strands.append(strand) }
                strand.offset += strand.length
            }
        }
        return [Airflow(fan: flow.fan, isInside: false, strands: room.strands, points: room.points),
                Airflow(fan: flow.fan, isInside: true, strands: inside.strands, points: inside.points)].compactMap { $0 }
    }

    private struct Stretch { var strands: [Strand] = [], points: [Point] = [] }

    /// How warm air is when it leaves. If nothing warm was in its way, it's only a little warmer than the room.
    private static func spent(passes warm: [Warmth], by line: [SIMD3<Float>]) -> SIMD2<Float> {
        line.contains { point in warm.contains { $0.reaches(point) } } ? Style.spent : Style.mixed + (Style.spent - Style.mixed) * 0.3
    }

    /// The space around a part that warms the air.
    private struct Warmth {
        let low: SIMD3<Float>, high: SIMD3<Float>

        init(_ part: MacBody.Part, in body: MacBody, margin: Float) {
            let turn = body.orientation(of: part), at = SIMD3(part.at[0], part.at[1], part.at[2])
            let half = SIMD3(part.size[0], part.size[1], part.size[2]) / 2
            let corners = (0..<8).map { corner in
                at + turn.act([corner & 1 == 0 ? -half.x : half.x, corner & 2 == 0 ? 0 : half.y * 2, corner & 4 == 0 ? -half.z : half.z])
            }
            low = corners.reduce(corners[0], simd_min) - margin
            high = corners.reduce(corners[0], simd_max) + margin
        }

        func reaches(_ point: SIMD3<Float>) -> Bool { all(point .>= low) && all(point .<= high) }
    }

    /// Where a bundle passes: a line, or part of a circle that lies flat, and how tall the bundle is there.
    private struct Gate {
        let from: SIMD3<Float>, to: SIMD3<Float>, height: Float
        let circle: (middle: SIMD3<Float>, radius: Float, start: Float, span: Float)?

        init?(_ gate: MacBody.Flow.Gate) {
            height = gate.height ?? 1
            if let from = gate.from.flatMap(vector), let to = gate.to.flatMap(vector) {
                (self.from, self.to, circle) = (from, to, nil)
            } else if let middle = gate.middle.flatMap(vector), let radius = gate.radius, let arc = gate.arc, arc.count == 2 {
                circle = (middle, radius, arc[0] * .pi / 180, (arc[1] - arc[0]) * .pi / 180)
                (from, to) = (middle, middle)
            } else { return nil }
        }

        var isRound: Bool { circle != nil }
        var middle: SIMD3<Float> { circle?.middle ?? (from + to) / 2 }
        var length: Float { circle.map { abs($0.span) * $0.radius } ?? distance(from, to) }
        var ends: [SIMD3<Float>] { [place(0, layer: 0, towards: .zero), place(1, layer: 0, towards: .zero)] }

        func outwards(_ s: Float) -> SIMD3<Float> {
            guard let circle else { return [0, 0, 0] }
            return [sin(circle.start + circle.span * s), 0, cos(circle.start + circle.span * s)]
        }

        func sideways(_ s: Float) -> SIMD3<Float> {
            if circle != nil { return cross([0, 1, 0], outwards(s)) }
            return from == to ? .zero : normalize(to - from)
        }

        /// - Parameters:
        ///   - s: How far along the line, from 0 to 1.
        ///   - layer: How far up or down in the bundle, from -0.5 to 0.5.
        ///   - way: Which way the air moves here.
        func place(_ s: Float, layer: Float, towards way: SIMD3<Float>) -> SIMD3<Float> {
            if let circle { return circle.middle + outwards(s) * circle.radius + [0, layer * height, 0] }
            let up = cross(way, to - from), size = simd_length(up)
            // The same way up at every gate, so strands don't change places.
            let isDown = size > 0.001 && (abs(up.y) > abs(up.x) ? up.y : up.x) < 0
            return from + (to - from) * s + (size > 0.001 ? up / size * layer * height * (isDown ? -1 : 1) : .zero)
        }
    }

    /// The fan, as the air sees it.
    private struct Wheel {
        let middle: SIMD3<Float>, axis: SIMD3<Float>, across: SIMD3<Float>, along: SIMD3<Float>
        let inlet: Float, rim: Float, direction: Float
        /// Air goes straight through this one.
        let isOpen: Bool

        init(_ part: MacBody.Part, in body: MacBody) {
            let turn = body.orientation(of: part)
            axis = turn.act([0, 1, 0])
            across = turn.act([1, 0, 0])
            along = cross(axis, across)
            // Just over the side where air goes in, around the blades.
            middle = SIMD3(part.at[0] + (part.offset ?? 0), part.at[1], part.at[2]) + axis * (part.size[1] + 0.8)
            rim = part.size[0] / 2 - abs(part.offset ?? 0)
            inlet = part.inlet ?? rim * 0.52
            direction = part.clockwise == false ? 1 : -1
            isOpen = part.kind == .axial
        }

        func flat(_ point: SIMD3<Float>) -> SIMD2<Float> { [dot(point - middle, across), dot(point - middle, along)] }

        /// The way around the fan for a strand that comes from a point, or leaves towards it: a straight line
        /// touches a circle, follows it the way the fan turns, and tightens into the inlet.
        /// - Parameters:
        ///   - ends: Both ends of the bundle, so that strands lie side by side instead of crossing.
        ///   - share: Where in the ring this one ends up, where that doesn't matter.
        func wind(to point: SIMD3<Float>, among ends: [SIMD2<Float>]?, share: Float, isLeaving: Bool) -> (ring: [SIMD3<Float>], touch: Float) {
            let place = flat(point), reach = simd_length(place), angle = atan2(place.y, place.x)
            // Air that leaves goes the other way when it's followed from the outside in.
            let way = isLeaving ? -direction : direction
            var k = share
            if let ends {
                let middle = (ends[0] + ends[1]) / 2, side = atan2(middle.y, middle.x) + way * .pi / 2
                let sides = ends.map { dot($0, [cos(side), sin(side)]) }, least = min(sides[0], sides[1]), most = max(sides[0], sides[1])
                if most - least > 1 { k = min(max((dot(place, [cos(side), sin(side)]) - least) / (most - least), 0), 1) }
            }
            let widest = min(rim * 0.94, inlet * 2), narrowest = inlet * 1.08
            let radius = min(narrowest + (widest - narrowest) * k, reach * 0.96)
            let touch = angle + way * acos(min(radius / max(reach, 0.001), 1))
            let turn = (isLeaving ? 1.7 : 3.4) + 0.9 * share, last = isLeaving ? narrowest : inlet * 0.94
            let steps = 30
            return ((0...steps).map { step in
                let t = Float(step) / Float(steps), around = touch + way * turn * t
                let r = radius + (min(last, radius) - radius) * pow(t, 1.3)
                // At the end it drops in.
                return middle + (across * cos(around) + along * sin(around)) * r - axis * 2 * pow(t, 6)
            }, touch)
        }
    }

    private nonisolated static func vector(_ list: [Float]) -> SIMD3<Float>? { list.count == 3 ? SIMD3(list[0], list[1], list[2]) : nil }

    private static func smooth(_ value: Float) -> Float {
        let t = min(max(value, 0), 1)
        return t * t * (3 - 2 * t)
    }

    // MARK: - Curves

    private static func length(_ line: [SIMD3<Float>]) -> Float { zip(line, line.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) } }

    /// Evenly spaced points on a smooth curve through the given ones.
    static func resample(_ control: [SIMD3<Float>], count: Int) -> [SIMD3<Float>] { evenly(smoothed(control), count: count) }

    /// A smooth curve through the given points, in 24 steps from one to the next.
    private static func smoothed(_ control: [SIMD3<Float>]) -> [SIMD3<Float>] {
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
        return fine
    }

    /// Takes the corners out of evenly spaced points. Both ends stay where they are.
    private static func relaxed(_ points: [SIMD3<Float>]) -> [SIMD3<Float>] {
        var points = points
        for _ in 0..<20 {
            var last = points[0]
            for index in 1..<(points.count - 1) {
                let here = points[index]
                points[index] = (last + here * 2 + points[index + 1]) / 4
                last = here
            }
        }
        return points
    }

    /// How far it is from a point under the Mac to the edge of its case.
    private static func covered(_ point: SIMD3<Float>, towards way: SIMD3<Float>, by shell: MacBody.Shell) -> Float {
        let across = abs(way.x) > 0.001 ? (shell.width / 2 - point.x * (way.x < 0 ? -1 : 1)) / abs(way.x) : .infinity
        let along = abs(way.z) > 0.001 ? (shell.depth / 2 - point.z * (way.z < 0 ? -1 : 1)) / abs(way.z) : .infinity
        let edge = min(across, along)
        return edge.isFinite ? max(edge, 0) : 0
    }

    private static func evenly(_ fine: [SIMD3<Float>], count: Int) -> [SIMD3<Float>] {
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
