import RealityKit
import SwiftUI

/// Shapes for the stage. All lengths are millimetres, converted to metres at the edge.
@MainActor
enum Meshes {
    static let mm: Float = 0.001

    nonisolated static func outline(width: Float, depth: Float, radius: Float) -> Path {
        let rect = CGRect(x: CGFloat(-width / 2), y: CGFloat(-depth / 2), width: CGFloat(width), height: CGFloat(depth))
        // Continuous corners, as on the hardware.
        return Path(roundedRect: rect, cornerRadius: CGFloat(radius), style: .continuous)
    }

    private static var jobs: [UUID: Task<Void, Never>] = [:]
    /// Stands in for a shape that's still being made.
    static let blank = MeshResource.generatePlane(width: 0, height: 0)

    /// The shapes made here, for as long as a Mac is being built. RealityKit would give their corners back
    /// one at a time, and that was a tenth of all the work it takes to open the window.
    private static var made: [ObjectIdentifier: (mesh: MeshResource, solid: Solid)] = [:]
    static func made(_ mesh: MeshResource) -> Solid? { made[ObjectIdentifier(mesh)]?.solid }
    /// The Mac is done, so nobody asks for them any more.
    static func forget() { made = [:] }

    /// The corners, which way each faces, and the triangles between them.
    typealias Solid = (positions: [SIMD3<Float>], normals: [SIMD3<Float>], triangles: [UInt32])

    /// Waits for every shape that has been asked for.
    static func finish() async { for job in Array(jobs.values) { await job.value } }

    /// Raises a flat outline into a solid whose underside sits at y = 0.
    /// The outline's x and y become the stage's x and z.
    ///
    /// RealityKit answers on its next frame, however small the shape. So this returns at once, and a
    /// whole Mac waits for one frame or two instead of one for each of its hundred shapes. Call
    /// `finish()` before using what's inside.
    /// - Parameter facing: Keeps only the faces that look up, or down.
    static func raise(_ outline: Path, height: Float, chamfer: Float = 0, topOnly: Bool = false, segments: Int = 10, facing: Facing? = nil) -> Entity {
        // Extrusion works along +z, so stand the outline up and then lay the result down.
        let flip = CGAffineTransform(scaleX: CGFloat(mm), y: CGFloat(-mm))
        var options = MeshResource.ShapeExtrusionOptions()
        // Chamfers are added to the depth, so take them off to keep the height exact.
        let bevel = min(chamfer, height * 0.45)
        options.extrusionMethod = .linear(depth: (height - bevel * (topOnly ? 1 : 2)) * mm)
        options.boundaryResolution = .uniformSegmentsPerSpan(segmentCount: segments)
        if bevel > 0 {
            options.chamferRadius = bevel * mm
            options.chamferMode = topOnly ? .front : .both
        }
        let holder = Entity(), model = ModelEntity(mesh: blank, materials: [])
        model.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        holder.addChild(model)
        // Mirroring reverses the winding, which would turn some shapes inside out.
        let shape = outline.applying(flip).normalized(eoFill: false), id = UUID()
        jobs[id] = Task { [options] in
            defer { jobs[id] = nil }
            do {
                let mesh = try merged(await MeshResource(extruding: shape, extrusionOptions: options), facing: facing)
                model.model?.mesh = mesh
                model.position.y = -mesh.bounds.min.z
            } catch {
                assertionFailure("Couldn't extrude \(shape.boundingRect): \(error)")
                model.removeFromParent()
            }
        }
        return holder
    }

    enum Facing: Float { case up = 1, down = -1 }

    /// Extruding makes several pieces per shape, and each one is a separate draw call.
    /// A keyboard alone comes to 390, so join them into one.
    private static func merged(_ mesh: MeshResource, facing side: Facing?) throws -> MeshResource {
        let parts = mesh.contents.models.flatMap { $0.parts.map(\.solid) }, solids = parts.compactMap { $0 }
        guard solids.count == parts.count else { return mesh }
        var (positions, normals, indices) = room(for: solids)
        for (own, partNormals, corners) in solids {
            let start = UInt32(positions.count)
            positions += own
            // RealityKit lights the underside of a shape as if it were the top, so turn those normals over.
            let first = corners.prefix(3).map { own[Int($0)] }
            let facing = first.count == 3 ? cross(first[1] - first[0], first[2] - first[0]).z : 0
            let isUnderside = facing < 0 && partNormals.allSatisfy { $0.z > 0.9 }
            for normal in partNormals { normals.append(isUnderside ? -normal : normal) }
            // Before it's laid down, a shape's top faces along z.
            for first in stride(from: 0, to: corners.count - 2, by: 3) where side.map({ normals[Int(start + corners[first])].z * $0.rawValue > 0.9 }) ?? true {
                for corner in corners[first...(first + 2)] { indices.append(corner + start) }
            }
        }
        return try solid(positions, normals, indices)
    }

    /// Empty, with room for all of them. Growing bit by bit would leave gaps in memory.
    private static func room(for solids: [Solid]) -> Solid {
        var all: Solid = ([], [], [])
        all.positions.reserveCapacity(solids.reduce(0) { $0 + $1.positions.count })
        all.normals.reserveCapacity(solids.reduce(0) { $0 + $1.normals.count })
        all.triangles.reserveCapacity(solids.reduce(0) { $0 + $1.triangles.count })
        return all
    }

    private static func solid(_ positions: [SIMD3<Float>], _ normals: [SIMD3<Float>], _ indices: [UInt32]) throws -> MeshResource {
        var descriptor = MeshDescriptor(name: "solid")
        descriptor.positions = MeshBuffer(positions)
        descriptor.normals = MeshBuffer(normals)
        descriptor.primitives = .triangles(indices)
        let mesh = try MeshResource.generate(from: [descriptor])
        made[ObjectIdentifier(mesh)] = (mesh, (positions, normals, indices))
        return mesh
    }

    /// The corner points of a rounded block standing on the desk, in metres.
    static func prism(width: Float, depth: Float, radius: Float, from low: Float, to high: Float) -> [SIMD3<Float>] {
        ring(width: width, depth: depth, radius: radius).flatMap { [SIMD3($0.x, low, $0.y) * mm, SIMD3($0.x, high, $0.y) * mm] }
    }

    /// Points around a rounded rectangle on the desk, as [x, z]. Every size has the same number of
    /// points in the same order, so rings of different sizes can be skinned together.
    /// - Parameters:
    ///   - stops: Extra points along the front edge, by their x, from left to right.
    ///   - backStops: The same for the back edge.
    nonisolated static func ring(width: Float, depth: Float, radius: Float, z middle: Float = 0, stops: [Float] = [], backStops: [Float] = []) -> [SIMD2<Float>] {
        var points: [SIMD2<Float>] = []
        func place(_ point: CGPoint) -> SIMD2<Float> { [Float(point.x), Float(point.y) + middle] }
        func line(to end: SIMD2<Float>) {
            let start = points.last ?? end
            if abs(start.y - end.y) < 0.01 {
                let extra = start.y > middle ? stops : backStops
                // Points beyond a short edge move to its end, so the number stays the same.
                points += (start.x < end.x ? extra : extra.reversed()).map { [min(max($0, min(start.x, end.x)), max(start.x, end.x)), end.y] }
            }
            points.append(end)
        }
        outline(width: width, depth: depth, radius: radius).forEach { element in
            switch element {
            case .move(let end): points.append(place(end))
            case .line(let end): line(to: place(end))
            case .quadCurve(let end, _): line(to: place(end))
            case .curve(let end, let first, let second):
                let a = points.last ?? .zero, b = place(first), c = place(second), d = place(end)
                points += bend(a, b, c, d)
            case .closeSubpath: if let start = points.first { line(to: start) }
            }
        }
        // The end meets the start.
        while points.count > 1, distance(points[0], points[points.count - 1]) < 0.001 { points.removeLast() }
        return points
    }

    /// Points along a curve, each turning by the same angle, so no edge can be seen however close you get.
    /// Even steps along the curve would bunch up where it's nearly straight.
    private nonisolated static func bend(_ a: SIMD2<Float>, _ b: SIMD2<Float>, _ c: SIMD2<Float>, _ d: SIMD2<Float>) -> [SIMD2<Float>] {
        func angle(_ from: SIMD2<Float>, _ to: SIMD2<Float>) -> Float { abs(atan2(from.x * to.y - from.y * to.x, dot(from, to))) }
        func point(_ t: Float) -> SIMD2<Float> {
            let u = 1 - t, start = a * (u * u * u) + b * (3 * u * u * t)
            return start + c * (3 * u * t * t) + d * (t * t * t)
        }
        let fine = 64, along = (0...fine).map { point(Float($0) / Float(fine)) }
        var turned: [Float] = [0]
        for index in 1..<fine { turned.append(turned[index - 1] + angle(along[index] - along[index - 1], along[index + 1] - along[index])) }
        turned.append(turned[fine - 1])
        let whole = turned[fine], steps = max(Int((whole * 180 / .pi / 2.6).rounded(.up)), 1)
        guard steps > 1 else { return [d] }
        var next = 0
        return (1..<steps).map { step in
            let wanted = whole * Float(step) / Float(steps)
            while turned[next + 1] < wanted { next += 1 }
            let share = (wanted - turned[next]) / max(turned[next + 1] - turned[next], 1e-6)
            return point((Float(next) + 0.5 + share) / Float(fine))
        } + [d]
    }

    /// The same line a little further in, everywhere by the same distance. A rounded rectangle with a smaller
    /// size and radius comes close, but its corners don't quite follow.
    nonisolated static func inset(_ ring: [SIMD2<Float>], by distance: Float) -> [SIMD2<Float>] {
        let middle = ring.reduce(.zero, +) / Float(max(ring.count, 1))
        return ring.indices.map { index in
            let along = ring[(index + 1) % ring.count] - ring[(index + ring.count - 1) % ring.count]
            let across = normalize(SIMD2(along.y, -along.x)) * distance
            return ring[index] + (dot(across, middle - ring[index]) > 0 ? across : -across)
        }
    }

    nonisolated static func path(_ ring: [SIMD2<Float>]) -> Path {
        Path { path in
            path.addLines(ring.map { CGPoint(x: CGFloat($0.x), y: CGFloat($0.y)) })
            path.closeSubpath()
        }
    }

    /// Stretches a surface over a stack of rings, for shapes an extrusion can't make.
    /// - Parameters:
    ///   - creases: Rings where the surface turns sharply. It flows smoothly over the others.
    ///   - floor: Closes the first ring.
    ///   - roof: Closes the last ring.
    ///   - inward: Faces the inside, for the walls of a hollow.
    static func skin(_ rings: [[SIMD3<Float>]], creases: Set<Int> = [], floor: Bool = false, roof: Bool = false, inward: Bool = false) -> Entity {
        let count = rings[0].count
        assert(rings.allSatisfy { $0.count == count }, "rings differ")
        /// Which way each band faces, at every point around it.
        var facing = zip(rings, rings.dropFirst()).map { low, high in
            (0..<count).map { index -> SIMD3<Float> in
                // The nearest neighbours that aren't in the same place.
                func neighbour(_ step: Int) -> Int {
                    var other = (index + step + count) % count
                    while other != index, distance(low[other] + high[other], low[index] + high[index]) < 0.02 { other = (other + step + count) % count }
                    return other
                }
                let next = neighbour(1), last = neighbour(-1)
                let normal = cross(low[next] + high[next] - low[last] - high[last], high[index] - low[index])
                return length_squared(normal) > 1e-8 ? normalize(normal) : .zero
            }
        }
        // Rings can run either way round, so check whether that came out facing outwards.
        var outwards: Float = 0
        for (band, normals) in facing.enumerated() {
            for (point, normal) in zip(rings[band], normals) { outwards += normal.x * point.x + normal.z * point.z }
        }
        let flips = (outwards < 0) != inward
        if flips { facing = facing.map { $0.map { -$0 } } }

        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [UInt32] = []
        func normal(_ ring: Int, _ band: Int, _ index: Int) -> SIMD3<Float> {
            let other = ring == band ? band - 1 : band + 1
            let own = facing[band][index]
            guard facing.indices.contains(other), !creases.contains(ring) else { return own == .zero ? [0, 1, 0] : own }
            let both = own + facing[other][index]
            return length_squared(both) > 1e-6 ? normalize(both) : [0, 1, 0]
        }
        for band in facing.indices {
            let start = UInt32(positions.count)
            for ring in [band, band + 1] {
                positions += rings[ring].map { $0 * mm }
                normals += (0..<count).map { normal(ring, band, $0) }
            }
            for index in 0..<UInt32(count) {
                let next = (index + 1) % UInt32(count), above = UInt32(count)
                let (a, b, c, d) = (start + index, start + next, start + next + above, start + index + above)
                indices += flips ? [a, c, b, a, d, c] : [a, b, c, a, c, d]
            }
        }
        // The outlines are convex, so a fan of triangles closes them.
        for (ring, isRoof) in [(rings[0], false), (rings[rings.count - 1], true)] where isRoof ? roof : floor {
            let start = UInt32(positions.count)
            let up: SIMD3<Float> = [0, isRoof != inward ? 1 : -1, 0]
            positions += ring.map { $0 * mm } + [ring.reduce(.zero, +) / Float(count) * mm]
            normals += Array(repeating: up, count: count + 1)
            let turns = cross(ring[1] - ring[0], ring[count / 2] - ring[0]).y * up.y > 0
            for index in 0..<UInt32(count) {
                let next = (index + 1) % UInt32(count), middle = UInt32(count)
                indices += turns ? [start + index, start + next, start + middle] : [start + next, start + index, start + middle]
            }
        }
        guard let mesh = try? solid(positions, normals, indices) else { return Entity() }
        return ModelEntity(mesh: mesh, materials: [])
    }

    /// Joins solids into one, so parts that share a material cost one draw call between them.
    static func join(_ entities: [Entity], in space: Entity) -> ModelEntity? {
        var pieces: [(solid: Solid, place: simd_float4x4)] = []
        func gather(_ entity: Entity) {
            if let mesh = entity.components[ModelComponent.self]?.mesh {
                let place = entity.transformMatrix(relativeTo: space)
                // Once they're joined, nobody asks for the pieces.
                let solids = made.removeValue(forKey: ObjectIdentifier(mesh)).map { [$0.solid] } ?? mesh.contents.models.flatMap { $0.parts.compactMap(\.solid) }
                pieces += solids.map { ($0, place) }
            }
            entity.children.forEach(gather)
        }
        entities.forEach(gather)
        var (positions, normals, indices) = room(for: pieces.map(\.solid))
        for (solid, place) in pieces {
            let start = UInt32(positions.count)
            for point in solid.positions { let p = place * SIMD4(point, 1); positions.append(SIMD3(p.x, p.y, p.z)) }
            for normal in solid.normals { let n = place * SIMD4(normal, 0); normals.append(normalize(SIMD3(n.x, n.y, n.z))) }
            for corner in solid.triangles { indices.append(corner + start) }
        }
        guard !indices.isEmpty else { return nil }
        return (try? solid(positions, normals, indices)).map { ModelEntity(mesh: $0, materials: []) }
    }

    static func slab(width: Float, depth: Float, height: Float, radius: Float, chamfer: Float = 0.6) -> Entity {
        raise(outline(width: width, depth: depth, radius: radius), height: height, chamfer: chamfer)
    }

    /// A round tube along a path. The path should bend gently.
    static func tube(_ path: [SIMD3<Float>], radius: Float) -> Entity {
        let around = 20
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [UInt32] = []
        var side = SIMD3<Float>(0, 0, 1)
        for index in path.indices {
            let along = normalize(path[min(index + 1, path.count - 1)] - path[max(index - 1, 0)])
            // Carry the last direction along, so the tube never twists.
            side = normalize(side - along * dot(side, along))
            let other = cross(along, side)
            for step in 0..<around {
                let angle = Float(step) / Float(around) * 2 * .pi
                let out = side * cos(angle) + other * sin(angle)
                positions.append((path[index] + out * radius) * mm)
                normals.append(out)
            }
            guard index > 0 else { continue }
            let row = UInt32(index * around), last = row - UInt32(around)
            for step in 0..<UInt32(around) {
                let next = (step + 1) % UInt32(around)
                indices += [last + step, last + next, row + next, last + step, row + next, row + step]
            }
        }
        guard let mesh = try? solid(positions, normals, indices) else { return Entity() }
        return ModelEntity(mesh: mesh, materials: [])
    }

    /// An upright surface along a line on the desk, with one picture stretched across it.
    static func wrap(_ points: [SIMD2<Float>], height: Float) -> MeshResource? {
        guard points.count > 1 else { return nil }
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], uvs: [SIMD2<Float>] = [], indices: [UInt32] = []
        let total = zip(points, points.dropFirst()).reduce(0) { $0 + distance($1.0, $1.1) }
        var travelled: Float = 0
        for index in points.indices {
            if index > 0 { travelled += distance(points[index], points[index - 1]) }
            let along = normalize(points[min(index + 1, points.count - 1)] - points[max(index - 1, 0)])
            for (y, v) in [(Float(0), Float(0)), (height, 1)] {
                positions.append(SIMD3(points[index].x, y, points[index].y) * mm)
                normals.append([-along.y, 0, along.x])
                uvs.append([travelled / total, v])
            }
            if index > 0 {
                let b = UInt32(index * 2), a = b - 2
                indices += [a, b, b + 1, a, b + 1, a + 1]
            }
        }
        var descriptor = MeshDescriptor(name: "wrap")
        descriptor.positions = MeshBuffer(positions)
        descriptor.normals = MeshBuffer(normals)
        descriptor.textureCoordinates = MeshBuffer(uvs)
        descriptor.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [descriptor])
    }

    /// The side of a cone or cylinder, with its texture repeated every `repeating` millimetres.
    static func band(bottom: Float, top: Float, height: Float, repeating: Float) -> MeshResource? {
        let steps = 120
        // A whole number of repeats, so the ends meet.
        let repeats = (2 * .pi * max(bottom, top) / repeating).rounded()
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], uvs: [SIMD2<Float>] = [], indices: [UInt32] = []
        for step in 0...steps {
            let share = Float(step) / Float(steps), angle = share * 2 * .pi
            let out = SIMD3<Float>(sin(angle), 0, cos(angle))
            for (radius, y, v) in [(bottom, Float(0), Float(0)), (top, height, 1)] {
                positions.append((out * radius + [0, y, 0]) * mm)
                normals.append(normalize(out + [0, (bottom - top) / height, 0]))
                uvs.append([share * repeats, v])
            }
            if step < steps {
                let a = UInt32(step * 2)
                indices += [a, a + 2, a + 3, a, a + 3, a + 1]
            }
        }
        var descriptor = MeshDescriptor(name: "band")
        descriptor.positions = MeshBuffer(positions)
        descriptor.normals = MeshBuffer(normals)
        descriptor.textureCoordinates = MeshBuffer(uvs)
        descriptor.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [descriptor])
    }

    /// Broad slanted blades that push air along the axis, for fans you can see straight through.
    static func propeller(radius: Float, hub: Float, height: Float, blades: Int) -> MeshResource? {
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [UInt32] = []
        let along = 8, across = 6
        for blade in 0..<blades {
            let start = Float(blade) / Float(blades) * 2 * .pi
            func point(_ i: Int, _ j: Int) -> SIMD3<Float> {
                let t = Float(i) / Float(along), s = Float(j) / Float(across)
                let r = hub + (radius - hub) * t
                // Each blade sweeps forward towards its tip, and leans over from top to bottom.
                let angle = start + 0.5 * t * t + (0.86 - 0.12 * t) * (s - 0.5)
                return [cos(angle) * r, height * (0.5 + (s - 0.5) * (0.94 - 0.30 * t)), sin(angle) * r]
            }
            for side in [Float(1), -1] {
                let base = UInt32(positions.count)
                for i in 0...along {
                    for j in 0...across {
                        let down = point(min(i + 1, along), j) - point(max(i - 1, 0), j), over = point(i, min(j + 1, across)) - point(i, max(j - 1, 0))
                        positions.append(point(i, j) * mm)
                        normals.append(normalize(cross(over, down)) * side)
                    }
                }
                for i in 0..<UInt32(along) {
                    for j in 0..<UInt32(across) {
                        let a = base + i * UInt32(across + 1) + j, b = a + 1, c = a + UInt32(across + 1), d = c + 1
                        indices += side > 0 ? [a, b, d, a, d, c] : [a, d, b, a, c, d]
                    }
                }
            }
        }
        var descriptor = MeshDescriptor(name: "propeller")
        descriptor.positions = MeshBuffer(positions)
        descriptor.normals = MeshBuffer(normals)
        descriptor.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [descriptor])
    }

    /// Fan blades with a swept, slightly curved shape, as one mesh centred on the hub.
    static func impeller(radius: Float, hub: Float, height: Float, blades: Int, direction: Float = 1) -> MeshResource? {
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [UInt32] = []
        let steps = 7
        for blade in 0..<blades {
            let start = Float(blade) / Float(blades) * 2 * .pi
            var previous: (SIMD3<Float>, SIMD3<Float>)?
            for step in 0...steps {
                let t = Float(step) / Float(steps)
                let r = hub + (radius - hub) * t
                let angle = start - (0.55 * t + 0.25 * t * t) * direction
                let p = SIMD3<Float>(cos(angle) * r, 0, sin(angle) * r) * mm
                let low = p + [0, 0, 0], high = p + [0, height * mm, 0]
                if let (lastLow, lastHigh) = previous {
                    let along = normalize(low - lastLow)
                    let normal = SIMD3<Float>(-along.z, 0, along.x)
                    // Two sides, so blades are visible from either direction.
                    for side in [normal, -normal] {
                        let base = UInt32(positions.count)
                        positions += [lastLow, low, high, lastHigh]
                        normals += Array(repeating: normalize(side + [0, 0.35, 0]), count: 4)
                        indices += side == normal
                            ? [base, base + 1, base + 2, base, base + 2, base + 3]
                            : [base, base + 2, base + 1, base, base + 3, base + 2]
                    }
                }
                previous = (low, high)
            }
        }
        var descriptor = MeshDescriptor(name: "impeller")
        descriptor.positions = MeshBuffer(positions)
        descriptor.normals = MeshBuffer(normals)
        descriptor.primitives = .triangles(indices)
        return try? MeshResource.generate(from: [descriptor])
    }
}

extension MeshResource.Part {
    /// Its shape, read in the types it's stored as. `triangleIndices` turns 16 bit numbers into 32 bit ones
    /// one at a time, which took a third of the time it takes to build a Mac.
    var solid: Meshes.Solid? {
        // `elements` grows bit by bit, because it doesn't know how many to expect.
        func points(_ id: MeshBuffers.Identifier) -> [SIMD3<Float>]? {
            buffers[id]?.get(SIMD3<Float>.self).map { stored in
                var all: [SIMD3<Float>] = []
                all.reserveCapacity(stored.count)
                all.append(contentsOf: stored)
                return all
            }
        }
        guard let positions = points(MeshBuffers.positions.id), let normals = points(MeshBuffers.normals.id), normals.count == positions.count,
              let triangles = buffers[MeshBuffers.triangleIndices.id]?.get(UInt16.self)?.elements.map(UInt32.init) ?? triangleIndices?.elements else { return nil }
        return (positions, normals, triangles)
    }
}

extension Entity {
    /// Applies one material to every mesh below this entity.
    func paint(_ material: any RealityKit.Material) {
        if let model = self as? ModelEntity, var component = model.model {
            component.materials = Array(repeating: material, count: max(1, component.mesh.expectedMaterialCount))
            model.model = component
        }
        for child in children { child.paint(material) }
    }

    func placed(_ x: Float, _ y: Float, _ z: Float) -> Self {
        position = SIMD3(x, y, z) * Meshes.mm
        return self
    }
}
