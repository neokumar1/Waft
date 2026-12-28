import Metal
import Synchronization

/// Lets the 3D Mac be drawn a little smaller than a large window and enlarges it, which can't be seen
/// but takes far less memory.
///
/// RealityKit sets memory for drawing aside in blocks of 132 MB. With smooth edges a frame needs 38 bytes
/// for every pixel, so the window Waft opens with fits in one on a Retina display.
final class Enlarger: Sendable {
    /// The most pixels that fit in one block.
    static let block = 3_200_000

    /// Something to draw on. Metal lets any thread use a texture, and only one frame has it at a time.
    struct Canvas: @unchecked Sendable { let texture: any MTLTexture }

    private let queue: any MTLCommandQueue
    private let pipeline: any MTLComputePipelineState
    /// The one that was used last, for the next frame.
    private let spare = Mutex<Canvas?>(nil)

    /// Nil if this Mac can't do it. Then everything is drawn at its full size.
    @concurrent init?() async {
        guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue(),
              let library = try? await device.makeLibrary(source: Self.shader, options: nil), let shader = library.makeFunction(name: "enlarge"),
              let pipeline = try? await device.makeComputePipelineState(function: shader) else { return nil }
        self.queue = queue
        self.pipeline = pipeline
    }

    /// How large to draw something that's shown at this size. The largest windows get more blocks,
    /// so that nothing is enlarged by more than 1.42, unless memory is short.
    static func size(for shown: (width: Int, height: Int), savesMemory: Bool) -> (width: Int, height: Int) {
        let pixels = shown.width * shown.height
        let blocks = savesMemory ? 1 : (pixels + 2 * block - 1) / (2 * block)
        guard pixels > blocks * block else { return shown }
        let scale = (Double(blocks * block) / Double(pixels)).squareRoot()
        return (Int(Double(shown.width) * scale), Int(Double(shown.height) * scale))
    }

    /// Give it back through `enlarge`.
    func canvas(_ size: (width: Int, height: Int), like texture: any MTLTexture) -> Canvas? {
        if let last = spare.withLock({ $0.take() }), last.texture.width == size.width, last.texture.height == size.height { return last }
        let description = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: texture.pixelFormat, width: size.width, height: size.height, mipmapped: false)
        description.usage = [.renderTarget, .shaderRead]
        description.storageMode = .private
        return queue.device.makeTexture(descriptor: description).map(Canvas.init)
    }

    /// The window is small enough to do without for now.
    func rest() { spare.withLock { $0 = nil } }

    func enlarge(_ canvas: Canvas, to whole: Canvas, completed: (@Sendable () -> Void)?) {
        guard let commands = queue.makeCommandBuffer(), let encoder = commands.makeComputeCommandEncoder() else { completed?(); return }
        encoder.setComputePipelineState(pipeline)
        encoder.setTexture(canvas.texture, index: 0)
        encoder.setTexture(whole.texture, index: 1)
        let width = pipeline.threadExecutionWidth
        encoder.dispatchThreads(MTLSize(width: whole.texture.width, height: whole.texture.height, depth: 1),
                                threadsPerThreadgroup: MTLSize(width: width, height: pipeline.maxTotalThreadsPerThreadgroup / width, depth: 1))
        encoder.endEncoding()
        commands.addCompletedHandler { [self] _ in
            spare.withLock { $0 = canvas }
            completed?()
        }
        commands.commit()
    }

    /// Catmull-Rom, which keeps edges sharp, in nine samples instead of sixteen.
    private static let shader = """
        #include <metal_stdlib>
        using namespace metal;

        kernel void enlarge(texture2d<float> from [[texture(0)]], texture2d<float, access::write> to [[texture(1)]],
                            uint2 at [[thread_position_in_grid]]) {
            constexpr sampler blend(filter::linear, address::clamp_to_edge);
            const float2 size(from.get_width(), from.get_height());
            const float2 place = (float2(at) + 0.5) / float2(to.get_width(), to.get_height()) * size;
            const float2 middle = floor(place - 0.5) + 0.5, f = place - middle;
            const float2 before = f * (-0.5 + f * (1.0 - 0.5 * f)), after = f * f * (0.5 * f - 0.5);
            const float2 right = f * (0.5 + f * (2.0 - 1.5 * f)), both = 1.0 - before - after;
            const float2 places[3] = {(middle - 1.0) / size, (middle + right / both) / size, (middle + 2.0) / size};
            const float2 shares[3] = {before, both, after};
            float3 sum = 0;
            for (int x = 0; x < 3; x++) {
                for (int y = 0; y < 3; y++) {
                    sum += from.sample(blend, float2(places[x].x, places[y].y)).rgb * shares[x].x * shares[y].y;
                }
            }
            to.write(float4(saturate(sum), 1), at);
        }
        """
}
