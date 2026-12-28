import CoreGraphics
import Metal
import Testing
import WaftCore
@testable import WaftStage

/// The picture that stands in for the 3D Mac while the window opens.
@MainActor @Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil)) struct PictureTests {
    private func stage() async throws -> MacStage {
        let body = try #require(MacBodies.body(model: "MacBookPro18,2", marketingName: ""))
        let stage = try await MacStage(body: body, finish: .matching(artwork: nil), chip: "M1 Max", fanCount: 2)
        stage.fit(StageRoom(size: CGSize(width: 240, height: 165), header: CGRect(x: 5, y: 5, width: 60, height: 15), coveredBottom: 30))
        return stage
    }

    /// How far apart two pictures are at the point where they differ most.
    private func difference(_ a: CGImage, _ b: CGImage) throws -> Int {
        let (a, b) = try (#require(a.dataProvider?.data as Data?), #require(b.dataProvider?.data as Data?))
        #expect(a.count == b.count)
        return a.withUnsafeBytes { a in
            b.withUnsafeBytes { b in
                var most = 0
                for index in 0..<a.count { most = max(most, abs(Int(a[index]) - Int(b[index]))) }
                return most
            }
        }
    }

    /// Otherwise the Mac would blink, or its parts would appear one after another, when the picture goes.
    @Test func firstLiveFrameLooksLikeThePicture() async throws {
        let stage = try await stage()
        stage.reading.fans = [Fan(id: 0, rpm: 5300, minimum: 1500, maximum: 5400), Fan(id: 1, rpm: 5300, minimum: 1500, maximum: 5400)]
        // The air rises from nothing, so there's none yet.
        stage.step(0)
        let first = try await stage.picture(width: 240, height: 165)
        for _ in 0..<10 { stage.step(1.0 / 60); _ = try await stage.picture(width: 240, height: 165) }
        let opening = try #require(try await stage.openingPicture(width: 240, height: 165))
        #expect(try difference(first, opening) <= 2)
    }

    @Test func itLooksTheSameWhateverTheMacIsDoing() async throws {
        let stage = try await stage()
        let before = try #require(try await stage.openingPicture(width: 240, height: 165))
        stage.reading = StageReading(temperatures: [.cpu: 90], fans: [Fan(id: 0, rpm: 5300, minimum: 1500, maximum: 5400), Fan(id: 1, rpm: 5300, minimum: 1500, maximum: 5400)], watts: 60)
        stage.orbit(dx: 90, dy: 20)
        for _ in 0..<60 { stage.step(1.0 / 60) }
        let turned = try await stage.picture(width: 240, height: 165)
        let after = try #require(try await stage.openingPicture(width: 240, height: 165))
        #expect(try difference(before, after) <= 2)
        #expect(try difference(before, turned) > 40)
        #expect(try difference(turned, try await stage.picture(width: 240, height: 165)) <= 2, "the window's own view should be back")
        stage.goInside()
        for _ in 0..<200 { stage.step(1.0 / 60) }
        #expect(try await stage.openingPicture(width: 240, height: 165) == nil)
    }
}
