import CoreGraphics
import Metal
import RealityKit

/// Draws moving air over a finished picture of the Mac.
///
/// While the camera rests, only the air changes. But RealityKit draws the whole Mac again for every
/// frame, and keeps books about all of its pieces, to move a few strands. So Waft keeps the last
/// picture of the Mac without its air, and the graphics chip draws the strands on top: it bends them,
/// lights them and hides what's behind the Mac by itself, from numbers that never change.
///
/// Nil where this isn't possible. Then RealityKit draws everything, and it looks the same.
@MainActor
final class AirPass {
    /// Everything that decides how the Mac looks. As long as it stays the same, so does the picture.
    struct Scene: Equatable {
        var rig: CameraRig.View
        var width: Int
        var height: Int
        /// Counts changes to the background, the screen and the like.
        var version: Int
    }

    /// A picture of the Mac without air, and how far away every point of it is.
    private struct Plate {
        var scene: Scene
        var picture: any MTLTexture
        var depth: any MTLTexture
        var matrix: simd_float4x4
    }

    /// RealityKit needs a few frames to have everything in place, for example a new wallpaper.
    private static let settling = 12

    private let queue: any MTLCommandQueue
    private let depthPipeline: any MTLRenderPipelineState
    private let platePipeline: any MTLRenderPipelineState
    private let onDark: any MTLRenderPipelineState
    private let onLight: any MTLRenderPipelineState
    private let finishPipeline: any MTLRenderPipelineState
    private let depthState: any MTLDepthStencilState
    private let points: any MTLBuffer
    private let strands: any MTLBuffer
    /// The corners of one strand. Every strand has the same.
    private let corners: any MTLBuffer
    private let coloursOnDark: any MTLTexture
    private let coloursOnLight: any MTLTexture
    /// The Mac's own shapes, which hide the air behind them.
    private let solid: (positions: any MTLBuffer, triangles: any MTLBuffer, bounds: BoundingBox)
    private let flows: [Airflow]
    private let starts: [Int]
    /// Where light adds up with more precision than a pixel has. It exists only inside the graphics chip,
    /// while it draws, and takes no memory.
    private var light: (any MTLTexture)?
    private var plate: Plate?
    private var waiting: (scene: Scene, frames: Int)?

    init?(_ air: Air, solid shapes: [Entity]) async {
        // From M1 on. The pretend graphics chip of a virtual Mac can't do everything this needs.
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7), let queue = device.makeCommandQueue(),
              let library = try? await device.makeLibrary(source: Self.shader, options: nil),
              let solid = Self.solid(shapes, on: device) else { return nil }
        func pipeline(_ vertex: String, _ fragment: String?, _ set: (MTLRenderPipelineDescriptor) -> Void = { _ in }) -> (any MTLRenderPipelineState)? {
            let descriptor = MTLRenderPipelineDescriptor()
            descriptor.vertexFunction = library.makeFunction(name: vertex)
            descriptor.fragmentFunction = fragment.flatMap(library.makeFunction)
            if fragment == nil {
                descriptor.depthAttachmentPixelFormat = .depth16Unorm
            } else {
                descriptor.colorAttachments[0].pixelFormat = .rgba16Float
                descriptor.colorAttachments[1].pixelFormat = .bgra8Unorm_srgb
            }
            set(descriptor)
            return try? device.makeRenderPipelineState(descriptor: descriptor)
        }
        func strand(adding: Bool) -> (any MTLRenderPipelineState)? {
            pipeline("strand", "air") { descriptor in
                let light = descriptor.colorAttachments[0]!
                light.isBlendingEnabled = true
                light.sourceRGBBlendFactor = .one
                light.destinationRGBBlendFactor = adding ? .one : .oneMinusSourceAlpha
                descriptor.colorAttachments[1].writeMask = []
            }
        }
        let depth = MTLDepthStencilDescriptor()
        depth.depthCompareFunction = .less
        depth.isDepthWriteEnabled = true
        var points: [Airflow.Point] = [], strands: [Airflow.Strand] = []
        for flow in air.flows { (points, strands) = (points + flow.points, strands + flow.strands) }
        var corners: [UInt16] = []
        for step in 0..<UInt16(Airflow.samples - 1) {
            let a = step * 2, b = a + 2
            corners += [a, a + 1, b + 1, a, b + 1, b]
        }
        guard let depthPipeline = pipeline("solid", nil), let platePipeline = pipeline("everywhere", "plate", { $0.colorAttachments[1].writeMask = [] }),
              let finishPipeline = pipeline("everywhere", "finish", { $0.colorAttachments[0].writeMask = [] }),
              let onDark = strand(adding: true), let onLight = strand(adding: false), let depthState = device.makeDepthStencilState(descriptor: depth),
              let pointBuffer = device.makeBuffer(points), let strandBuffer = device.makeBuffer(strands), let cornerBuffer = device.makeBuffer(corners),
              let coloursOnDark = Self.colours(Textures.airColoursOnDark, on: device), let coloursOnLight = Self.colours(Textures.airColoursOnLight, on: device) else { return nil }
        self.queue = queue
        self.solid = solid
        (self.depthPipeline, self.platePipeline, self.finishPipeline, self.depthState) = (depthPipeline, platePipeline, finishPipeline, depthState)
        (self.onDark, self.onLight, self.coloursOnDark, self.coloursOnLight) = (onDark, onLight, coloursOnDark, coloursOnLight)
        (self.points, self.strands, self.corners) = (pointBuffer, strandBuffer, cornerBuffer)
        flows = air.flows
        starts = air.starts
    }

    // MARK: - The picture of the Mac

    func hasPicture(of scene: Scene) -> Bool { plate?.scene == scene }

    /// Whether RealityKit has shown this long enough. Call it once for every frame it draws.
    func isSettled(in scene: Scene) -> Bool {
        if waiting?.scene != scene { waiting = (scene, 0) }
        waiting?.frames += 1
        return (waiting?.frames ?? 0) > Self.settling
    }

    /// Somewhere to draw the Mac without its air. Then call `draw`, as soon as it's finished.
    func makePlate(for scene: Scene) -> (any MTLTexture)? {
        waiting = nil
        // One at a time, or there would be memory for two for a moment.
        let last = plate
        plate = nil
        func texture(_ format: MTLPixelFormat, _ usage: MTLTextureUsage, like old: (any MTLTexture)?) -> (any MTLTexture)? {
            if let old, old.width == scene.width, old.height == scene.height { return old }
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: scene.width, height: scene.height, mipmapped: false)
            descriptor.usage = usage
            descriptor.storageMode = .private
            return queue.device.makeTexture(descriptor: descriptor)
        }
        let everything = flows.reduce(solid.bounds) { $0.union($1.bounds) }
        guard let picture = texture(.bgra8Unorm_srgb, [.renderTarget, .shaderRead, .shaderWrite], like: last?.picture),
              let depth = texture(.depth16Unorm, [.renderTarget, .shaderRead], like: last?.depth) else { return nil }
        let plate = Plate(scene: scene, picture: picture, depth: depth, matrix: scene.rig.matrix(aspect: Float(scene.width) / Float(scene.height), around: everything))
        measureDepth(plate)
        self.plate = plate
        return picture
    }

    /// The camera is on its way, or the case is open. That can take a while, so give the memory back.
    func rest() {
        plate = nil
        waiting = nil
    }

    private func measureDepth(_ plate: Plate) {
        let pass = MTLRenderPassDescriptor()
        pass.depthAttachment.texture = plate.depth
        pass.depthAttachment.loadAction = .clear
        pass.depthAttachment.clearDepth = 1
        pass.depthAttachment.storeAction = .store
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        encoder.setRenderPipelineState(depthPipeline)
        encoder.setDepthStencilState(depthState)
        encoder.setVertexBuffer(solid.positions, offset: 0, index: 0)
        withUnsafeBytes(of: plate.matrix) { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 1) }
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: solid.triangles.length / MemoryLayout<UInt32>.stride, indexType: .uint32,
                                      indexBuffer: solid.triangles, indexBufferOffset: 0)
        encoder.endEncoding()
        commands.commit()
    }

    // MARK: - A frame

    /// Everything one frame needs, so it can also be drawn later and from another thread.
    struct Frame: @unchecked Sendable {
        fileprivate let commands: any MTLCommandBuffer
        /// Hands the frame to the graphics chip, which shows it by itself once it's drawn.
        func draw(on screen: (any MTLDrawable)? = nil, completed: (@Sendable () -> Void)? = nil) {
            if let screen { commands.present(screen) }
            if let completed { commands.addCompletedHandler { _ in completed() } }
            commands.commit()
        }
    }

    /// The air as it is now, on the picture of the Mac. Nil if there's no picture of this scene.
    func frame(of scene: Scene, on texture: any MTLTexture, isDark: Bool) -> Frame? {
        guard let plate, plate.scene == scene, let commands = queue.makeCommandBuffer() else { return nil }
        let pass = MTLRenderPassDescriptor()
        if light.map({ ($0.width, $0.height) != (texture.width, texture.height) }) ?? true {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba16Float, width: texture.width, height: texture.height, mipmapped: false)
            descriptor.usage = .renderTarget
            descriptor.storageMode = .memoryless
            light = queue.device.makeTexture(descriptor: descriptor)
        }
        pass.colorAttachments[0].texture = light
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .dontCare
        pass.colorAttachments[1].texture = texture
        pass.colorAttachments[1].loadAction = .dontCare
        pass.colorAttachments[1].storeAction = .store
        guard light != nil, let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return nil }
        encoder.setRenderPipelineState(platePipeline)
        encoder.setFragmentTexture(plate.picture, index: 0)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        let eye = plate.scene.rig.eye
        var view = View(matrix: plate.matrix, eye: eye, pixel: 2 * tan(CameraRig.fieldOfView * .pi / 360) / Float(texture.height))
        encoder.setRenderPipelineState(isDark ? onDark : onLight)
        encoder.setVertexBuffer(points, offset: 0, index: 0)
        encoder.setVertexBuffer(strands, offset: 0, index: 1)
        encoder.setVertexBytes(&view, length: MemoryLayout<View>.stride, index: 2)
        encoder.setFragmentTexture(isDark ? coloursOnDark : coloursOnLight, index: 0)
        encoder.setFragmentTexture(plate.depth, index: 1)
        // The farthest first, as RealityKit does it.
        let visible = flows.indices.filter { flows[$0].isVisible }.sorted { distance(flows[$0].bounds.center, eye) > distance(flows[$1].bounds.center, eye) }
        for index in visible {
            var breath = flows[index].breath
            encoder.setVertexBytes(&breath, length: MemoryLayout<Airflow.Breath>.stride, index: 3)
            encoder.drawIndexedPrimitives(type: .triangle, indexCount: corners.length / MemoryLayout<UInt16>.stride, indexType: .uint16, indexBuffer: corners,
                                          indexBufferOffset: 0, instanceCount: flows[index].strandCount, baseVertex: 0, baseInstance: starts[index])
        }
        encoder.setRenderPipelineState(finishPipeline)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
        encoder.endEncoding()
        return Frame(commands: commands)
    }

    private struct View {
        var matrix: simd_float4x4
        var eye: SIMD3<Float>
        /// How large a pixel is, a metre away.
        var pixel: Float
    }

    // MARK: - What never changes

    /// Every solid shape in one piece, where it stands.
    private static func solid(_ entities: [Entity], on device: any MTLDevice) -> (positions: any MTLBuffer, triangles: any MTLBuffer, bounds: BoundingBox)? {
        var positions: [SIMD3<Float>] = [], triangles: [UInt32] = []
        func add(_ entity: Entity) {
            if let model = entity.components[ModelComponent.self] {
                let contents = model.mesh.contents, place = entity.transformMatrix(relativeTo: nil)
                for instance in contents.instances {
                    guard let shape = contents.models[instance.model] else { continue }
                    let whole = place * instance.transform
                    for part in shape.parts where model.materials.indices.contains(part.materialIndex) ? model.materials[part.materialIndex].isSolid : true {
                        guard let piece = part.solid else { continue }
                        let start = UInt32(positions.count)
                        positions += piece.positions.map { point in
                            let moved = whole * SIMD4(point, 1)
                            return [moved.x, moved.y, moved.z]
                        }
                        triangles += piece.triangles.map { $0 + start }
                    }
                }
            }
            entity.children.forEach(add)
        }
        entities.forEach(add)
        guard !triangles.isEmpty, let positionBuffer = device.makeBuffer(positions), let triangleBuffer = device.makeBuffer(triangles) else { return nil }
        return (positionBuffer, triangleBuffer, positions.reduce(BoundingBox()) { $0.union($1) })
    }

    private static func colours(_ image: CGImage?, on device: any MTLDevice) -> (any MTLTexture)? {
        guard let image, let data = image.dataProvider?.data as Data? else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: image.width, height: image.height, mipmapped: false)
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        data.withUnsafeBytes {
            texture.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0, withBytes: $0.baseAddress!, bytesPerRow: image.bytesPerRow)
        }
        return texture
    }

    /// The same sums as in `Airflow.place` and `Airflow.light`, which RealityKit gets its air from.
    private static let shader = """
        #include <metal_stdlib>
        using namespace metal;

        struct Point { float3 place, along; float reach, solid, heat, warming; };
        struct Strand { float length, offset, pace, joins, glow; };
        struct View { float4x4 matrix; float3 eye; float pixel; };
        struct Breath { float level, warmth, opacity, cycles; };
        /// `across` runs from -1 to 1 between the ribbon's edges, and a little further.
        struct Ribbon { float4 place [[position]]; float across [[center_no_perspective]]; float strength, heat; };
        struct Light { float4 sum [[color(0)]]; };

        constant int samples = \(Airflow.samples);
        constant float wavelength = \(Airflow.wavelength);
        /// RealityKit mixes light in the colours of Display P3. These are the columns that turn sRGB into those.
        constant float3x3 wide = float3x3(float3(0.8225, 0.0332, 0.0171), float3(0.1774, 0.9669, 0.0724), float3(0, 0, 0.9108));

        vertex float4 solid(uint index [[vertex_id]], device const float3 *positions [[buffer(0)]], constant float4x4 &matrix [[buffer(1)]]) {
            return matrix * float4(positions[index], 1);
        }

        vertex Ribbon strand(uint corner [[vertex_id]], uint index [[instance_id]], device const Point *points [[buffer(0)]],
                             device const Strand *strands [[buffer(1)]], constant View &view [[buffer(2)]], constant Breath &breath [[buffer(3)]]) {
            const int step = corner / 2;
            device const Point &point = points[index * samples + step];
            device const Strand &strand = strands[index];

            const float3 facing = cross(point.along, view.eye - point.place);
            const float size = length(facing);
            // A pixel wider on both sides, for those that a ribbon covers only partly.
            const float wider = 1 + view.pixel * (view.matrix * float4(point.place, 1)).w / point.reach;
            const float across = corner % 2 == 0 ? -wider : wider;

            const float present = smoothstep(0, 1, (breath.level + 0.12 - strand.joins) / 0.2) * smoothstep(0, 1, breath.level / 0.06)
                * (0.72 + 0.28 * breath.level) * breath.opacity;
            const float wave = fract(float(step) * strand.length / wavelength / float(samples - 1) + strand.offset - fract(breath.cycles * strand.pace));
            const float streak = strand.glow > 0 ? 0.7 : smoothstep(0, 1, wave / 0.7) * smoothstep(0, 1, (1 - wave) / 0.3);

            Ribbon out;
            out.place = view.matrix * float4(point.place + (size > 0.0001 ? facing * (point.reach * across / size) : 0), 1);
            out.across = across;
            out.strength = max(present * point.solid * (0.42 + 0.58 * streak), 0.02);
            out.heat = min(point.heat + point.warming * breath.warmth, 0.98);
            return out;
        }

        fragment Light air(Ribbon in [[stage_in]], texture2d<float> colours [[texture(0)]], depth2d<float> mac [[texture(1)]]) {
            constexpr sampler blend(filter::linear, address::clamp_to_edge);
            constexpr sampler nearer(filter::linear, address::clamp_to_edge, compare_func::less_equal);
            // How much of this pixel the Mac leaves free. Four looks, so its edge stays smooth.
            const float2 size(mac.get_width(), mac.get_height());
            float seen = 0;
            for (int look = 0; look < 4; look++) {
                const float2 aside(look & 1 ? 0.25 : -0.25, look & 2 ? 0.25 : -0.25);
                seen += mac.sample_compare(nearer, (in.place.xy + aside) / size, in.place.z) / 4;
            }
            // How solid the ribbon is, at the four points of a pixel that RealityKit looks at. Like RealityKit,
            // this goes on past the middle of a thin ribbon as if it got stronger still. That makes thin ones
            // brighter, and nobody should see them change when the camera comes to rest.
            constexpr float2 spots[4] = { {-0.125, -0.375}, {0.375, -0.125}, {-0.375, 0.125}, {0.125, 0.375} };
            const float2 slope(dfdx(in.across), dfdy(in.across));
            float solid = 0;
            for (int spot = 0; spot < 4; spot++) {
                const float there = in.across + dot(slope, spots[spot]);
                if (abs(there) > 1) { continue; }
                const float share = 1 - in.across * sign(there);
                solid += colours.sample(blend, float2(0.02 + (in.strength - 0.02) * share, 0.5), level(0)).a / 4;
            }
            solid *= seen;
            // The colour from the solid side of the picture.
            const float3 colour = wide * colours.sample(blend, float2(1, 1 - in.heat)).rgb;
            return { float4(colour * solid, solid) };
        }

        vertex float4 everywhere(uint corner [[vertex_id]]) { return float4(corner == 1 ? 3 : -1, corner == 2 ? 3 : -1, 0, 1); }

        fragment Light plate(float4 place [[position]], texture2d<float> picture [[texture(0)]]) { return { float4(picture.read(uint2(place.xy)).rgb, 1) }; }

        struct Pixel { float4 colour [[color(1)]]; };
        fragment Pixel finish(Light light) { return { float4(saturate(light.sum.rgb), 1) }; }
        """
}

extension MTLDevice {
    fileprivate func makeBuffer<Value>(_ values: [Value]) -> (any MTLBuffer)? {
        values.withUnsafeBytes { bytes in bytes.baseAddress.flatMap { makeBuffer(bytes: $0, length: bytes.count) } }
    }
}

extension RealityKit.Material {
    /// Whether it hides what's behind it.
    var isSolid: Bool {
        switch self {
        case let material as UnlitMaterial: if case .transparent = material.blending { false } else { true }
        case let material as PhysicallyBasedMaterial: if case .transparent = material.blending { false } else { true }
        default: true
        }
    }
}

extension CameraRig {
    /// From where the camera looks at what.
    struct View: Equatable {
        var eye: SIMD3<Float>, right: SIMD3<Float>, up: SIMD3<Float>, forward: SIMD3<Float>

        /// The same picture as RealityKit's camera makes, with depths from 0 to 1 that just cover a box.
        func matrix(aspect: Float, around box: BoundingBox) -> simd_float4x4 {
            let corners = (0..<8).map { corner in
                SIMD3(corner & 1 == 0 ? box.min.x : box.max.x, corner & 2 == 0 ? box.min.y : box.max.y, corner & 4 == 0 ? box.min.z : box.max.z)
            }
            let depths = corners.map { dot($0 - eye, forward) }
            let near = max((depths.min() ?? 0) * 0.98, 0.02), far = max((depths.max() ?? 1) * 1.02, near + 0.1)
            let scale = 1 / tan(CameraRig.fieldOfView * .pi / 360), slope = far / (far - near)
            let rows = simd_float4x4(rows: [
                SIMD4(right * scale / aspect, -dot(right, eye) * scale / aspect), SIMD4(up * scale, -dot(up, eye) * scale),
                SIMD4(forward * slope, -(dot(forward, eye) + near) * slope), SIMD4(forward, -dot(forward, eye)),
            ])
            return rows
        }
    }

    var view: View {
        let (right, up, forward) = axes
        return View(eye: position, right: right, up: up, forward: forward)
    }
}
