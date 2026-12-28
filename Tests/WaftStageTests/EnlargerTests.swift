import CoreGraphics
import Metal
import Testing
@testable import WaftStage

struct EnlargerTests {
    /// Everything from the smallest window to a Pro Display XDR.
    private static let sizes = [(960, 640), (1440, 960), (2160, 1480), (2160, 2900), (3456, 2160), (5120, 2880), (6016, 3384)]

    @Test(arguments: sizes) func keepsTheShapeAndStaysInsideTheBlocks(_ width: Int, _ height: Int) {
        for savesMemory in [false, true] {
            let size = Enlarger.size(for: (width, height), savesMemory: savesMemory)
            let blocks = (Double(size.width * size.height) / Double(Enlarger.block)).rounded(.up)
            #expect(size.width <= width && size.height <= height)
            #expect(abs(Double(size.width) / Double(size.height) - Double(width) / Double(height)) < 0.003)
            #expect(savesMemory ? blocks <= 1 : Double(width) / Double(size.width) < 1.42)
        }
    }

    @Test func everydayWindowsAreDrawnAsTheyAre() {
        #expect(Enlarger.size(for: (1440, 960), savesMemory: true) == (1440, 960))
        #expect(Enlarger.size(for: (2160, 1480), savesMemory: true) == (2160, 1480), "The window Waft opens with")
    }

    /// One colour has to come out as the same colour everywhere, right up to the edges.
    @Test(.enabled(if: MTLCreateSystemDefaultDevice() != nil)) func addsNothingOfItsOwn() async throws {
        let enlarger = try #require(await Enlarger()), device = try #require(MTLCreateSystemDefaultDevice())
        func texture(_ width: Int, _ height: Int) throws -> any MTLTexture {
            let size = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: width, height: height, mipmapped: false)
            size.usage = [.shaderRead, .shaderWrite, .renderTarget]
            size.storageMode = .shared
            return try #require(device.makeTexture(descriptor: size))
        }
        let small = try texture(70, 50), large = try texture(97, 69), colour: [UInt8] = [200, 90, 30, 255]
        small.replace(region: MTLRegionMake2D(0, 0, 70, 50), mipmapLevel: 0, withBytes: (0..<3500).flatMap { _ in colour }, bytesPerRow: 280)
        let from = Enlarger.Canvas(texture: small), to = Enlarger.Canvas(texture: large)
        await withCheckedContinuation { done in enlarger.enlarge(from, to: to) { done.resume() } }
        var bytes = [UInt8](repeating: 0, count: 97 * 69 * 4)
        large.getBytes(&bytes, bytesPerRow: 97 * 4, from: MTLRegionMake2D(0, 0, 97, 69), mipmapLevel: 0)
        #expect(bytes.enumerated().allSatisfy { abs(Int($0.element) - Int(colour[$0.offset % 4])) <= 1 })
    }
}
