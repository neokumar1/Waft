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

    /// Raises a flat outline into a solid whose underside sits at y = 0.
    /// The outline's x and y become the stage's x and z.
    static func raise(_ outline: Path, height: Float, chamfer: Float = 0, topOnly: Bool = false, segments: Int = 10) async -> Entity {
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
        let holder = Entity()
        let mesh: MeshResource
        do {
            // Mirroring reverses the winding, which would turn some shapes inside out.
            mesh = try await merged(MeshResource(extruding: outline.applying(flip).normalized(eoFill: false), extrusionOptions: options))
        } catch {
            assertionFailure("Couldn't extrude \(outline.boundingRect): \(error)")
            return holder
        }
        let model = ModelEntity(mesh: mesh, materials: [])
        model.orientation = simd_quatf(angle: -.pi / 2, axis: [1, 0, 0])
        model.position.y = -mesh.bounds.min.z
        holder.addChild(model)
        return holder
    }

    /// Extruding makes several pieces per shape, and each one is a separate draw call.
    /// A keyboard alone comes to 390, so join them into one.
    private static func merged(_ mesh: MeshResource) async throws -> MeshResource {
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [UInt32] = []
        for part in mesh.contents.models.flatMap({ Array($0.parts) }) {
            guard let triangles = part.triangleIndices, let partNormals = part.normals, partNormals.count == part.positions.count else { return mesh }
            let start = UInt32(positions.count)
            positions += part.positions.elements
            normals += partNormals.elements
            indices += triangles.elements.map { $0 + start }
        }
        return try await solid(positions, normals, indices)
    }

    private static func solid(_ positions: [SIMD3<Float>], _ normals: [SIMD3<Float>], _ indices: [UInt32]) async throws -> MeshResource {
        var descriptor = MeshDescriptor(name: "solid")
        descriptor.positions = MeshBuffer(positions)
        descriptor.normals = MeshBuffer(normals)
        descriptor.primitives = .triangles(indices)
        return try await MeshResource(from: [descriptor])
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
                for step in 1...5 {
                    let t = Float(step) / 5, u = 1 - t
                    points.append(a * (u * u * u) + b * (3 * u * u * t) + c * (3 * u * t * t) + d * (t * t * t))
                }
            case .closeSubpath: if let start = points.first { line(to: start) }
            }
        }
        // The end meets the start.
        while points.count > 1, distance(points[0], points[points.count - 1]) < 0.001 { points.removeLast() }
        return points
    }

    /// Stretches a surface over a stack of rings, for shapes an extrusion can't make.
    /// - Parameters:
    ///   - creases: Rings where the surface turns sharply. It flows smoothly over the others.
    ///   - floor: Closes the first ring.
    ///   - roof: Closes the last ring.
    ///   - inward: Faces the inside, for the walls of a hollow.
    static func skin(_ rings: [[SIMD3<Float>]], creases: Set<Int> = [], floor: Bool = false, roof: Bool = false, inward: Bool = false) async -> Entity {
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
        guard let mesh = try? await solid(positions, normals, indices) else { return Entity() }
        return ModelEntity(mesh: mesh, materials: [])
    }

    /// Joins solids into one, so parts that share a material cost one draw call between them.
    static func join(_ entities: [Entity], in space: Entity) async -> ModelEntity? {
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [UInt32] = []
        func gather(_ entity: Entity) {
            for part in entity.components[ModelComponent.self]?.mesh.contents.models.flatMap({ Array($0.parts) }) ?? [] {
                guard let triangles = part.triangleIndices, let own = part.normals, own.count == part.positions.count else { continue }
                let start = UInt32(positions.count)
                let matrix = entity.transformMatrix(relativeTo: space)
                positions += part.positions.elements.map { let p = matrix * SIMD4($0, 1); return SIMD3(p.x, p.y, p.z) }
                normals += own.elements.map { let n = matrix * SIMD4($0, 0); return normalize(SIMD3(n.x, n.y, n.z)) }
                indices += triangles.elements.map { $0 + start }
            }
            for child in entity.children { gather(child) }
        }
        entities.forEach(gather)
        guard !indices.isEmpty else { return nil }
        return (try? await solid(positions, normals, indices)).map { ModelEntity(mesh: $0, materials: []) }
    }

    static func slab(width: Float, depth: Float, height: Float, radius: Float, chamfer: Float = 0.6) async -> Entity {
        await raise(outline(width: width, depth: depth, radius: radius), height: height, chamfer: chamfer)
    }

    /// An upright ring facing outwards, with its texture repeated every `repeating` millimetres.
    static func band(radius: Float, height: Float, repeating: Float) -> MeshResource? {
        let steps = 96
        // A whole number of repeats, so the ends meet.
        let repeats = (2 * .pi * radius / repeating).rounded()
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], uvs: [SIMD2<Float>] = [], indices: [UInt32] = []
        for step in 0...steps {
            let share = Float(step) / Float(steps), angle = share * 2 * .pi
            let out = SIMD3<Float>(sin(angle), 0, cos(angle))
            for (y, v) in [(Float(0), Float(0)), (height, 1)] {
                positions.append((out * radius + [0, y, 0]) * mm)
                normals.append(out)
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

    /// Fan blades with a swept, slightly curved shape, as one mesh centred on the hub.
    static func impeller(radius: Float, hub: Float, height: Float, blades: Int) -> MeshResource? {
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [UInt32] = []
        let steps = 7
        for blade in 0..<blades {
            let start = Float(blade) / Float(blades) * 2 * .pi
            var previous: (SIMD3<Float>, SIMD3<Float>)?
            for step in 0...steps {
                let t = Float(step) / Float(steps)
                let r = hub + (radius - hub) * t
                let angle = start - 0.55 * t - 0.25 * t * t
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
