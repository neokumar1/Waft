import RealityKit
import SwiftUI

/// Shapes for the stage. All lengths are millimetres, converted to metres at the edge.
@MainActor
enum Meshes {
    static let mm: Float = 0.001

    static func outline(width: Float, depth: Float, radius: Float) -> Path {
        let rect = CGRect(x: CGFloat(-width / 2), y: CGFloat(-depth / 2), width: CGFloat(width), height: CGFloat(depth))
        // Continuous corners, as on the hardware.
        return Path(roundedRect: rect, cornerRadius: CGFloat(radius), style: .continuous)
    }

    /// Raises a flat outline into a solid whose underside sits at y = 0.
    /// The outline's x and y become the stage's x and z.
    /// - Parameter taper: The share of the full height to keep at a given z, for wedge shapes.
    static func raise(_ outline: Path, height: Float, chamfer: Float = 0, topOnly: Bool = false, bottomOnly: Bool = false, segments: Int = 10,
                      taper: ((Float) -> Float)? = nil) async -> Entity {
        // Extrusion works along +z, so stand the outline up and then lay the result down.
        let flip = CGAffineTransform(scaleX: CGFloat(mm), y: CGFloat(-mm))
        var options = MeshResource.ShapeExtrusionOptions()
        // Chamfers are added to the depth, so take them off to keep the height exact.
        let bevel = min(chamfer, height * 0.45)
        options.extrusionMethod = .linear(depth: (height - bevel * (topOnly || bottomOnly ? 1 : 2)) * mm)
        options.boundaryResolution = .uniformSegmentsPerSpan(segmentCount: segments)
        if bevel > 0 {
            options.chamferRadius = bevel * mm
            options.chamferMode = topOnly ? .front : bottomOnly ? .back : .both
        }
        let holder = Entity()
        let mesh: MeshResource
        do {
            // Mirroring reverses the winding, which would turn some shapes inside out.
            mesh = try await merged(MeshResource(extruding: outline.applying(flip).normalized(eoFill: false), extrusionOptions: options), taper: taper)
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
    private static func merged(_ mesh: MeshResource, taper: ((Float) -> Float)?) async throws -> MeshResource {
        var positions: [SIMD3<Float>] = [], normals: [SIMD3<Float>] = [], indices: [UInt32] = []
        for part in mesh.contents.models.flatMap({ Array($0.parts) }) {
            guard let triangles = part.triangleIndices, let partNormals = part.normals, partNormals.count == part.positions.count else { return mesh }
            let start = UInt32(positions.count)
            positions += part.positions.elements
            normals += partNormals.elements
            indices += triangles.elements.map { $0 + start }
        }
        if let taper {
            // Before it's laid down, a solid's height runs along z and the stage's z along -y.
            let base = mesh.bounds.min.z
            for index in positions.indices { positions[index].z = base + (positions[index].z - base) * taper(-positions[index].y / mm) }
        }
        var descriptor = MeshDescriptor(name: "solid")
        descriptor.positions = MeshBuffer(positions)
        descriptor.normals = MeshBuffer(normals)
        descriptor.primitives = .triangles(indices)
        return try await MeshResource(from: [descriptor])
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
        var descriptor = MeshDescriptor(name: "joined")
        descriptor.positions = MeshBuffer(positions)
        descriptor.normals = MeshBuffer(normals)
        descriptor.primitives = .triangles(indices)
        return (try? await MeshResource(from: [descriptor])).map { ModelEntity(mesh: $0, materials: []) }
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
