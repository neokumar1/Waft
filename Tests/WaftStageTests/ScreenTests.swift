import Foundation
import Metal
import Testing
@testable import WaftStage

/// The Mac's own screen, which films look at closely and play Waft on.
@MainActor @Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil)) struct ScreenTests {
    private func stage(_ model: String = "MacBookPro18,2") async throws -> MacStage {
        let body = try #require(MacBodies.body(model: model, marketingName: ""))
        return try await MacStage(body: body, finish: .matching(artwork: nil), chip: "M1 Max", fanCount: body.fanCount)
    }

    /// Otherwise the pointer in a film would miss what it clicks.
    @Test(arguments: [SIMD2<Float>(0, 0), [0.35, -0.375], [-0.4, 0.3]], [Float(0.5), 1, 2]) func looksAtThePointItIsTold(point: SIMD2<Float>, span: Float) async throws {
        let stage = try await stage(), size = CGSize(width: 1600, height: 900)
        func place(_ x: Float, _ y: Float) throws -> CGPoint { stage.rig.extent(of: [try #require(stage.builder.screenPoint(x, y)).point], in: size).origin }

        for yaw in [Float(0), 25] {
            stage.pose(screen: point, yaw: yaw, pitch: 0, span: span)
            let middle = try place(point.x, point.y)
            #expect(abs(middle.x - 800) < 1 && abs(middle.y - 450) < 1, "\(middle) from \(yaw)°")
        }
        // Straight on, the view is as high as asked, right side up and not mirrored.
        stage.pose(screen: point, yaw: 0, pitch: 0, span: span)
        let (top, bottom) = try (place(point.x, point.y - span / 2), place(point.x, point.y + span / 2))
        #expect(abs(top.y) < 2 && abs(bottom.y - 900) < 2, "from \(top.y) to \(bottom.y)")
        #expect(try place(point.x + 0.1, point.y).x > 800)
    }

    @Test func aLentScreenIsAsSharpAsARealOne() async throws {
        let (picture, glass) = try #require(try await stage().lendScreen(scale: 10))
        #expect(glass.width == picture.descriptor.width && glass.height == picture.descriptor.height)
        // A 16-inch MacBook Pro has 3456 by 2234 pixels.
        #expect(abs(glass.width - 3456) < 30 && abs(glass.height - 2234) < 30, "\(glass.width) by \(glass.height)")

        // White where the picture shows, and black in the notch and the corners.
        let data = try #require(glass.dataProvider?.data as Data?), pixel = glass.bitsPerPixel / 8
        func light(_ x: Int, _ y: Int) -> UInt8 { data[y * glass.bytesPerRow + x * pixel + 1] }
        #expect(light(glass.width / 2, glass.height / 2) == 255)
        #expect(light(glass.width / 2, 10) == 0, "the notch")
        #expect(light(2, 2) == 0, "a corner")
        #expect(light(glass.width / 4, 10) == 255, "beside the notch")
    }

    @Test func aMacWithoutAScreenHasNoneToLend() async throws {
        let stage = try await stage("Mac16,11")
        #expect(try stage.lendScreen(scale: 10) == nil)
        #expect(stage.builder.screenPoint(0, 0) == nil)
    }

    /// Macs in a film's line-up are as large next to each other as they are on a desk.
    @Test func showsAsMuchAsAsked() async throws {
        let stage = try await stage("Mac16,11"), size = CGSize(width: 900, height: 900)
        stage.pose(yaw: 0, pitch: 0, distance: stage.distance(showing: 760), openness: 0, depth: 0)
        let target = stage.rig.home.target, half = 380 * Meshes.mm
        let seen = stage.rig.extent(of: [target - SIMD3(0, half, 0), target + SIMD3(0, half, 0)], in: size)
        #expect(abs(seen.height - 900) < 2, "\(seen)")
    }
}
