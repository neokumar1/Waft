import CoreGraphics
import Metal
import RealityKit

/// Draws moving air and turning fans over a finished picture of the Mac.
///
/// While the camera rests, nothing else changes. But RealityKit draws the whole Mac again for every
/// frame, and keeps books about all of its pieces, to move a few strands. So Waft keeps the last
/// picture of the Mac without its air, and the graphics chip draws the strands on top: it bends them,
/// lights them and hides what's behind the Mac by itself, from numbers that never change.
///
/// With the case open, the fans turn too. Their blades look the same again after one gap between two of
/// them, so RealityKit draws a few positions on the way there once, and those are played over and over.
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
        /// What's there to hide the air.
        var solid = Solid.closed
        /// Whether fans turn where they can be seen.
        var isTurning = false
        /// Counts changes to how warm the parts look. RealityKit needs only one frame to show those.
        var glow = 0

        func isSame(as other: Scene?) -> Bool {
            guard var other else { return false }
            other.glow = glow
            return self == other
        }
    }

    /// The case is solid, or made of glass, and then the parts over the chip may have faded too.
    enum Solid { case closed, open, faded }

    /// A picture of the Mac without air, and how far away every point of it is.
    private struct Plate {
        var scene: Scene
        var picture: any MTLTexture
        var depth: any MTLTexture
        var matrix: simd_float4x4
        var strips: [Strip] = []
        /// How many positions of the blades RealityKit still has to draw.
        var missing = 0
    }

    /// Where one fan is in the picture, and how it looks there with its blades in every position.
    private struct Strip {
        var fan: FanNode
        /// Around the blades, in pixels, and as triangles that share the first corner.
        var outline: [SIMD2<Float>]
        var corner: SIMD2<Int>
        var positions: any MTLTexture
    }

    /// Between two of these, the picture fades from one to the next.
    static let positions = 16
    /// Up close, a fan can fill the window. Pictures of that would take too much memory, so then RealityKit goes on drawing.
    private static let mostBytes = 72 << 20

    /// RealityKit needs a few frames to have everything in place, for example a new wallpaper.
    private static let settling = 12

    private let queue: any MTLCommandQueue
    private let depthPipeline: any MTLRenderPipelineState
    private let platePipeline: any MTLRenderPipelineState
    private let bladesPipeline: any MTLRenderPipelineState
    private let hazePipeline: any MTLRenderPipelineState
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
    private let solid: Shapes
    private let flows: [Airflow]
    private let starts: [Int]
    private let fans: [FanNode]
    /// Where light adds up with more precision than a pixel has. It exists only inside the graphics chip,
    /// while it draws, and takes no memory.
    private var light: (any MTLTexture)?
    private var plate: Plate?
    private var waiting: (scene: Scene, frames: Int)?
    /// A scene that would take too much memory.
    private var impossible: Scene?
    /// The latest frame, which may still need the picture.
    private var latest: (any MTLCommandBuffer)?

    /// Solid shapes in one piece, sorted by when they're there.
    private struct Shapes {
        var positions: any MTLBuffer, triangles: any MTLBuffer
        var bounds: BoundingBox
        /// Where the ones that are there begin and end among the triangles.
        var closed: Range<Int>, open: Range<Int>, faded: Range<Int>

        subscript(_ solid: Solid) -> Range<Int> {
            switch solid {
            case .closed: closed
            case .open: open
            case .faded: faded
            }
        }
    }

    /// - Parameters:
    ///   - cover: What's there only while the case is closed.
    ///   - rest: What's always there.
    ///   - insides: What's there only while it's open.
    ///   - above: Those of them that can fade.
    init?(_ air: Air, fans: [FanNode], cover: [Entity], rest: [Entity], insides: [Entity], above: [Entity]) async {
        // From M1 on. The pretend graphics chip of a virtual Mac can't do everything this needs.
        guard let device = MTLCreateSystemDefaultDevice(), device.supportsFamily(.apple7), let queue = device.makeCommandQueue(),
              let library = try? await device.makeLibrary(source: Self.shader, options: nil),
              let solid = Self.solid(cover, rest, insides, above, on: device) else { return nil }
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
        func layer(_ vertex: String, _ fragment: String, adding: Bool) -> (any MTLRenderPipelineState)? {
            pipeline(vertex, fragment) { descriptor in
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
              let bladesPipeline = layer("outline", "blades", adding: true), let hazePipeline = layer("disc", "haze", adding: false),
              let onDark = layer("strand", "air", adding: true), let onLight = layer("strand", "air", adding: false), let depthState = device.makeDepthStencilState(descriptor: depth),
              let pointBuffer = device.makeBuffer(points), let strandBuffer = device.makeBuffer(strands), let cornerBuffer = device.makeBuffer(corners),
              let coloursOnDark = Self.colours(Textures.airColoursOnDark, on: device), let coloursOnLight = Self.colours(Textures.airColoursOnLight, on: device) else { return nil }
        self.queue = queue
        self.solid = solid
        (self.depthPipeline, self.platePipeline, self.finishPipeline, self.depthState) = (depthPipeline, platePipeline, finishPipeline, depthState)
        (self.bladesPipeline, self.hazePipeline) = (bladesPipeline, hazePipeline)
        (self.onDark, self.onLight, self.coloursOnDark, self.coloursOnLight) = (onDark, onLight, coloursOnDark, coloursOnLight)
        (self.points, self.strands, self.corners) = (pointBuffer, strandBuffer, cornerBuffer)
        flows = air.flows
        starts = air.starts
        self.fans = fans
    }

    // MARK: - The picture of the Mac

    func hasPicture(of scene: Scene) -> Bool { plate?.missing == 0 && plate?.scene == scene }

    /// Whether only the parts' glow has changed since the picture was made.
    func isOutdated(for scene: Scene) -> Bool { plate?.missing == 0 && plate?.scene != scene && scene.isSame(as: plate?.scene) }

    /// The picture, to draw the Mac into again with its new glow. Nil while the last frame still needs it.
    func renew(for scene: Scene) -> (any MTLTexture)? {
        guard isOutdated(for: scene), latest.map({ $0.status == .completed || $0.status == .error }) ?? true else { return nil }
        plate?.scene = scene
        return plate?.picture
    }

    /// Whether RealityKit has shown this long enough. Call it once for every frame it draws.
    func isSettled(in scene: Scene) -> Bool {
        guard !scene.isSame(as: impossible) else { return false }
        if !scene.isSame(as: waiting?.scene) { waiting = (scene, 0) }
        waiting?.frames += 1
        return (waiting?.frames ?? 0) > Self.settling
    }

    /// Somewhere to draw the Mac without its air, and with its blades in which position if they turn. Call `keep` once that's
    /// drawn, and this again until there's a picture of the scene. Nil if it can't be done.
    func expose(_ scene: Scene) -> (picture: any MTLTexture, position: Int?)? {
        if plate == nil || !scene.isSame(as: plate?.scene), !makePlate(for: scene) {
            impossible = scene
            return nil
        }
        plate?.scene = scene
        guard let picture = plate?.picture, let missing = plate?.missing, missing > 0 else { return plate.map { ($0.picture, nil) } }
        // The first position comes last, because that one stays.
        return (picture, missing - 1)
    }

    /// Copies the blades from the picture that `expose` asked for.
    func keep(_ position: Int) -> Frame? {
        guard let plate, plate.missing == position + 1, let commands = queue.makeCommandBuffer(), let encoder = commands.makeBlitCommandEncoder() else { return nil }
        for strip in plate.strips {
            encoder.copy(from: plate.picture, sourceSlice: 0, sourceLevel: 0, sourceOrigin: MTLOrigin(x: strip.corner.x, y: strip.corner.y, z: 0),
                         sourceSize: MTLSize(width: strip.positions.width, height: strip.positions.height, depth: 1),
                         to: strip.positions, destinationSlice: position, destinationLevel: 0, destinationOrigin: MTLOrigin())
        }
        encoder.endEncoding()
        self.plate?.missing = position
        return Frame(commands: commands)
    }

    private func makePlate(for scene: Scene) -> Bool {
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
        let matrix = scene.rig.matrix(aspect: Float(scene.width) / Float(scene.height), around: everything)
        guard let strips = scene.isTurning ? strips(of: scene, seen: matrix) : [] else { return false }
        guard let picture = texture(.bgra8Unorm_srgb, [.renderTarget, .shaderRead, .shaderWrite], like: last?.picture),
              let depth = texture(.depth16Unorm, [.renderTarget, .shaderRead], like: last?.depth) else { return false }
        let plate = Plate(scene: scene, picture: picture, depth: depth, matrix: matrix, strips: strips, missing: strips.isEmpty ? 0 : Self.positions)
        measureDepth(plate)
        self.plate = plate
        return true
    }

    /// Room for every fan in view. Nil if that's too much.
    private func strips(of scene: Scene, seen matrix: simd_float4x4) -> [Strip]? {
        let size = SIMD2(scene.width, scene.height)
        var bytes = 0
        let places = fans.compactMap { fan -> (fan: FanNode, outline: [SIMD2<Float>], corner: SIMD2<Int>, size: SIMD2<Int>)? in
            let outline = CameraRig.hull(fan.rim().map { point in
                let place = matrix * SIMD4(point, 1)
                return SIMD2(place.x / place.w * 0.5 + 0.5, 0.5 - place.y / place.w * 0.5) * SIMD2<Float>(size)
            })
            let low = outline.reduce(SIMD2(repeating: .infinity), simd_min), high = outline.reduce(SIMD2(repeating: -.infinity), simd_max)
            guard outline.count > 2, low.x < Float(size.x), low.y < Float(size.y), high.x > 0, high.y > 0 else { return nil }
            let corner = SIMD2(max(Int(low.x), 0), max(Int(low.y), 0)), end = SIMD2(min(Int(high.x) + 1, size.x), min(Int(high.y) + 1, size.y))
            bytes += (end.x - corner.x) * (end.y - corner.y) * 4 * Self.positions
            return (fan, outline, corner, end &- corner)
        }
        guard bytes <= Self.mostBytes else { return nil }
        let strips = places.compactMap { place -> Strip? in
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: place.size.x, height: place.size.y, mipmapped: false)
            descriptor.textureType = .type2DArray
            descriptor.arrayLength = Self.positions
            descriptor.usage = .shaderRead
            descriptor.storageMode = .private
            return queue.device.makeTexture(descriptor: descriptor).map { Strip(fan: place.fan, outline: place.outline, corner: place.corner, positions: $0) }
        }
        return strips.count == places.count ? strips : nil
    }

    /// The camera is on its way. That can take a while, so give the memory back.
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
        // As in RealityKit, nothing has a back.
        encoder.setFrontFacing(.counterClockwise)
        encoder.setCullMode(.back)
        encoder.setVertexBuffer(solid.positions, offset: 0, index: 0)
        withUnsafeBytes(of: plate.matrix) { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 1) }
        let there = solid[plate.scene.solid]
        encoder.drawIndexedPrimitives(type: .triangle, indexCount: there.count, indexType: .uint32,
                                      indexBuffer: solid.triangles, indexBufferOffset: there.lowerBound * MemoryLayout<UInt32>.stride)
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

    /// The fans and the air as they are now, on the picture of the Mac. Nil if there's no picture of this scene. Its glow may be a bit old.
    func frame(of scene: Scene, on texture: any MTLTexture, isDark: Bool) -> Frame? {
        guard let plate, plate.missing == 0, scene.isSame(as: plate.scene), let commands = queue.makeCommandBuffer() else { return nil }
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

        turn(plate, with: encoder)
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
        latest = commands
        return Frame(commands: commands)
    }

    /// Draws only what the blades change about the picture, so a part's new glow beside them can't leave a seam.
    private func turn(_ plate: Plate, with encoder: any MTLRenderCommandEncoder) {
        guard !plate.strips.isEmpty else { return }
        encoder.setRenderPipelineState(bladesPipeline)
        for strip in plate.strips {
            let turned = strip.fan.angle / strip.fan.gap, position = (turned - turned.rounded(.down)) * Float(Self.positions)
            var blades = Blades(size: [Float(plate.scene.width), Float(plate.scene.height)], corner: [Float(strip.corner.x), Float(strip.corner.y)], position: position)
            strip.outline.withUnsafeBytes { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 0) }
            encoder.setVertexBytes(&blades, length: MemoryLayout<Blades>.stride, index: 1)
            encoder.setFragmentBytes(&blades, length: MemoryLayout<Blades>.stride, index: 1)
            encoder.setFragmentTexture(strip.positions, index: 0)
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: (strip.outline.count - 2) * 3)
        }
        encoder.setRenderPipelineState(hazePipeline)
        encoder.setFragmentTexture(plate.depth, index: 1)
        withUnsafeBytes(of: plate.matrix) { encoder.setVertexBytes($0.baseAddress!, length: $0.count, index: 1) }
        for fan in plate.strips.map(\.fan) where fan.haze > 0 {
            var disc = fan.disc(from: plate.scene.rig.eye)
            encoder.setVertexBytes(&disc, length: MemoryLayout<FanNode.Disc>.stride, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }
    }

    private struct Blades { var size: SIMD2<Float>, corner: SIMD2<Float>, position: Float }

    private struct View {
        var matrix: simd_float4x4
        var eye: SIMD3<Float>
        /// How large a pixel is, a metre away.
        var pixel: Float
    }

    // MARK: - What never changes

    /// Every solid shape in one piece, where it stands.
    private static func solid(_ cover: [Entity], _ rest: [Entity], _ insides: [Entity], _ above: [Entity], on device: any MTLDevice) -> Shapes? {
        var pieces: [(solid: Meshes.Solid, place: simd_float4x4)] = [], count = 0
        func add(_ entity: Entity) {
            if let model = entity.components[ModelComponent.self] {
                let contents = model.mesh.contents, place = entity.transformMatrix(relativeTo: nil)
                for instance in contents.instances {
                    guard let shape = contents.models[instance.model] else { continue }
                    let whole = place * instance.transform
                    for part in shape.parts where model.materials.indices.contains(part.materialIndex) && model.materials[part.materialIndex].isSolid {
                        guard let piece = Meshes.made(model.mesh) ?? part.solid else { continue }
                        pieces.append((piece, whole))
                        count += piece.triangles.count
                    }
                }
            }
            entity.children.forEach(add)
        }
        // In this order, what's there is always one stretch.
        let ends = [cover, rest, insides, above].map { entities in
            entities.forEach(add)
            return count
        }
        // Straight to where the graphics chip reads them.
        guard count > 0, let positions = device.makeBuffer(length: pieces.reduce(0) { $0 + $1.solid.positions.count } * MemoryLayout<SIMD3<Float>>.stride),
              let triangles = device.makeBuffer(length: count * MemoryLayout<UInt32>.stride) else { return nil }
        var point = positions.contents().assumingMemoryBound(to: SIMD3<Float>.self), corner = triangles.contents().assumingMemoryBound(to: UInt32.self)
        var start: UInt32 = 0, low = SIMD3<Float>(repeating: .infinity), high = -low
        for (solid, place) in pieces {
            for position in solid.positions {
                let moved = place * SIMD4(position, 1)
                point.pointee = [moved.x, moved.y, moved.z]
                (low, high) = (min(low, point.pointee), max(high, point.pointee))
                point += 1
            }
            for index in solid.triangles {
                corner.pointee = index + start
                corner += 1
            }
            start += UInt32(solid.positions.count)
        }
        return Shapes(positions: positions, triangles: triangles, bounds: BoundingBox(min: low, max: high),
                      closed: 0..<ends[1], open: ends[0]..<ends[3], faded: ends[0]..<ends[2])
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
            const float wave = fract(float(step) * strand.length / float(samples - 1) + strand.offset - fract(breath.cycles * strand.pace));
            const float streak = strand.glow > 0 ? 0.7 : smoothstep(0, 1, wave / 0.7) * smoothstep(0, 1, (1 - wave) / 0.3);

            Ribbon out;
            out.place = view.matrix * float4(point.place + (size > 0.0001 ? facing * (point.reach * across / size) : 0), 1);
            out.across = across;
            out.strength = max(present * point.solid * (0.42 + 0.58 * streak), 0.02);
            out.heat = min(point.heat + point.warming * breath.warmth, 0.98);
            return out;
        }

        /// How much of this pixel the Mac leaves free. Four looks, so its edge stays smooth.
        static float free(float4 place, depth2d<float> mac) {
            constexpr sampler nearer(filter::linear, address::clamp_to_edge, compare_func::less_equal);
            const float2 size(mac.get_width(), mac.get_height());
            float seen = 0;
            for (int look = 0; look < 4; look++) {
                const float2 aside(look & 1 ? 0.25 : -0.25, look & 2 ? 0.25 : -0.25);
                seen += mac.sample_compare(nearer, (place.xy + aside) / size, place.z) / 4;
            }
            return seen;
        }

        fragment Light air(Ribbon in [[stage_in]], texture2d<float> colours [[texture(0)]], depth2d<float> mac [[texture(1)]]) {
            constexpr sampler blend(filter::linear, address::clamp_to_edge);
            const float seen = free(in.place, mac);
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

        /// Positions are numbers from 0 up to how many there are, and between two of them the picture fades.
        struct Blades { float2 size, corner; float position; };

        vertex float4 outline(uint corner [[vertex_id]], constant float2 *points [[buffer(0)]], constant Blades &blades [[buffer(1)]]) {
            const float2 place = points[corner % 3 == 0 ? 0 : corner / 3 + corner % 3] / blades.size;
            return float4(place.x * 2 - 1, 1 - place.y * 2, 0, 1);
        }

        fragment Light blades(float4 place [[position]], constant Blades &blades [[buffer(1)]], texture2d_array<float> positions [[texture(0)]]) {
            const uint2 spot = uint2(place.xy - blades.corner);
            const uint position = uint(blades.position), count = positions.get_array_size();
            const float3 now = mix(positions.read(spot, position % count).rgb, positions.read(spot, (position + 1) % count).rgb, fract(blades.position));
            return { float4(now - positions.read(spot, 0).rgb, 0) };
        }

        struct Disc { float3 middle, right, ahead; float haze; };
        struct Haze { float4 place [[position]]; float2 spot; float haze; };

        vertex Haze disc(uint corner [[vertex_id]], constant Disc &disc [[buffer(0)]], constant float4x4 &matrix [[buffer(1)]]) {
            Haze out;
            // A little larger than the circle, for its soft edge.
            out.spot = float2(corner & 1 ? 1.1 : -1.1, corner & 2 ? 1.1 : -1.1);
            out.place = matrix * float4(disc.middle + disc.right * out.spot.x + disc.ahead * out.spot.y, 1);
            out.haze = disc.haze;
            return out;
        }

        fragment Light haze(Haze in [[stage_in]], depth2d<float> mac [[texture(1)]]) {
            const float edge = length(in.spot), solid = in.haze * saturate((1 - edge) / fwidth(edge) + 0.5) * free(in.place, mac);
            return { float4(float3(\(FanNode.hazeLight)) * solid, solid) };
        }

        struct Pixel { float4 colour [[color(1)]]; };
        fragment Pixel finish(Light light) { return { float4(saturate(light.sum.rgb), 1) }; }
        """
}

extension MTLDevice {
    fileprivate func makeBuffer<Value>(_ values: [Value]) -> (any MTLBuffer)? {
        values.withUnsafeBytes { bytes in bytes.baseAddress.flatMap { makeBuffer(bytes: $0, length: bytes.count) } }
    }
}

extension FanNode {
    /// The haze's colour, and how bright that is as light.
    static let hazeShade = 0.55, hazeLight = pow((hazeShade + 0.055) / 1.055, 2.4)

    /// The haze, as the graphics chip draws it: a circle, given by its middle and two directions as long as its radius.
    struct Disc { var middle: SIMD3<Float>, right: SIMD3<Float>, ahead: SIMD3<Float>, haze: Float }

    func disc(from eye: SIMD3<Float>) -> Disc {
        let place = blur.transformMatrix(relativeTo: nil)
        func direction(_ column: SIMD4<Float>) -> SIMD3<Float> { [column.x, column.y, column.z] }
        let middle = direction(place.columns.3), up = direction(place.columns.1) * 0.1 * Meshes.mm
        // The side that can be seen.
        return Disc(middle: middle + (dot(eye - middle, up) > 0 ? up : -up), right: direction(place.columns.0) * blurRadius,
                    ahead: direction(place.columns.2) * blurRadius, haze: haze)
    }

    /// Points around everything that turns, above and below it.
    func rim() -> [SIMD3<Float>] {
        let bounds = rotor.visualBounds(recursive: true, relativeTo: rotor), reach = simd_max(simd_abs(bounds.min), simd_abs(bounds.max)), radius = max(reach.x, reach.z) * 1.02
        let place = rotor.transformMatrix(relativeTo: nil)
        return (0..<48).map { step in
            let angle = Float(step / 2) * .pi / 12, point = place * SIMD4(cos(angle) * radius, step % 2 == 0 ? bounds.min.y : bounds.max.y, sin(angle) * radius, 1)
            return [point.x, point.y, point.z]
        }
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
