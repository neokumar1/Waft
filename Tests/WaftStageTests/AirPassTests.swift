import CoreGraphics
import Metal
import Testing
import WaftCore
@testable import WaftStage

/// While the camera rests, Waft draws the air and the fans by itself. Nobody may notice when that begins or ends.
@MainActor @Suite(.enabled(if: MTLCreateSystemDefaultDevice()?.supportsFamily(.apple7) == true)) struct AirPassTests {
    private static let light = CGColor(srgbRed: 0.95, green: 0.95, blue: 0.96, alpha: 1), dark = CGColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
    private let size = (width: 720, height: 495)

    private func stage(_ model: String, isDark: Bool = true, yaw: Float, pitch: Float) async throws -> MacStage {
        let body = try #require(MacBodies.body(model: model, marketingName: ""))
        let stage = try await MacStage(body: body, finish: .matching(artwork: nil), chip: "M1 Max", fanCount: body.fanCount)
        stage.background = isDark ? Self.dark : Self.light
        stage.reading = StageReading(temperatures: [.cpu: 80], fans: (0..<body.fanCount).map { Fan(id: $0, rpm: 5000, minimum: 1500, maximum: 5400) }, watts: 60)
        stage.look(yaw: yaw, pitch: pitch, distance: 1)
        for _ in 0..<90 { stage.step(1.0 / 30) }
        return stage
    }

    private func picture(_ stage: MacStage) async throws -> CGImage { try await stage.picture(width: size.width, height: size.height) }

    private func texture() throws -> any MTLTexture {
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: size.width, height: size.height, mipmapped: false)
        return try #require(MTLCreateSystemDefaultDevice()?.makeTexture(descriptor: descriptor))
    }

    /// The first frames are RealityKit's.
    private func settle(_ stage: MacStage) async throws {
        let texture = try texture()
        for _ in 0..<40 where !stage.isAirAlone(on: texture) { _ = try await picture(stage) }
        #expect(stage.isAirAlone(on: texture))
    }

    /// The average difference of all pixels, and the share of them that differ enough to see.
    private func difference(_ a: CGImage, _ b: CGImage) throws -> (average: Double, visible: Double) {
        let (a, b) = try (#require(a.dataProvider?.data as Data?), #require(b.dataProvider?.data as Data?))
        var sum = 0, seen = 0
        a.withUnsafeBytes { a in
            b.withUnsafeBytes { b in
                for index in 0..<min(a.count, b.count) {
                    let gap = abs(Int(a[index]) - Int(b[index]))
                    sum += gap
                    if gap > 24 { seen += 1 }
                }
            }
        }
        return (Double(sum) / Double(a.count), Double(seen) / Double(a.count))
    }

    /// Where air passes behind the lid, the stand and the case, and in front of a grille. An iMac's front stays when
    /// it opens, and so does a Mac Studio's floor, so those are looked at from more sides.
    @Test(arguments: [("MacBookPro18,2", 200, 20), ("MacBookPro18,2", 28, 20), ("iMac21,1", 200, 10), ("iMac21,1", 90, 10), ("iMac21,1", -60, 35),
                      ("iMac21,1", 28, 20), ("Mac13,1", 200, 10), ("Mac13,1", 90, 10), ("Mac14,8", 30, 15)])
    func looksLikeRealityKit(_ view: (model: String, yaw: Int, pitch: Int)) async throws {
        let stage = try await stage(view.model, yaw: Float(view.yaw), pitch: Float(view.pitch))
        var last: (image: CGImage, gap: Double)?
        for isDark in [true, false] {
            stage.background = isDark ? Self.dark : Self.light
            stage.drawsAirAlone = true
            try await settle(stage)
            let own = try await picture(stage)
            stage.drawsAirAlone = false
            let whole = try await picture(stage), gap = try difference(own, whole)
            #expect(gap.average < 0.15 && gap.visible < 0.0006, "\(gap), dark: \(isDark)")
            last = (whole, gap.average)
        }
        // And there was some air to compare, far more than the difference. An iMac hides nearly all of it from the side.
        stage.reading.fans = stage.reading.fans.map { Fan(id: $0.id, rpm: 0, minimum: $0.minimum, maximum: $0.maximum) }
        for _ in 0..<300 { stage.step(1.0 / 30) }
        let (moving, gap) = try #require(last), still = try await picture(stage)
        #expect(try gap < 0.005 || difference(still, moving).average > gap * 4)
    }

    /// With the case open there's glass around the air, and blades that turn. They're drawn from a few positions, so most
    /// frames fall between two of those.
    @Test(arguments: ["MacBookPro18,2", "iMac21,1", "Mac13,1", "Mac14,8", "Mac16,10"]) func looksLikeRealityKitInside(model: String) async throws {
        var stages: [MacStage] = []
        for isOwn in [true, false] {
            let stage = try await stage(model, yaw: 28, pitch: 20)
            stage.drawsAirAlone = isOwn
            stage.goInside()
            for _ in 0..<200 { stage.step(1.0 / 30) }
            stages.append(stage)
        }
        for isDark in [true, false] {
            for stage in stages { stage.background = isDark ? Self.dark : Self.light }
            try await settle(stages[0])
            // The slower they turn, the better each blade can be seen. For that, the picture of the Mac can stay.
            for rpm in [5000.0, 1500] {
                for stage in stages {
                    stage.reading.fans = stage.reading.fans.map { Fan(id: $0.id, rpm: rpm, minimum: $0.minimum, maximum: $0.maximum) }
                    for _ in 0..<200 { stage.step(1.0 / 47) }
                }
                #expect(try stages[0].isAirAlone(on: texture()))
                let own = try await picture(stages[0]), whole = try await picture(stages[1]), gap = try difference(own, whole)
                #expect(gap.average < 0.5 && gap.visible < 0.002, "\(gap), dark: \(isDark), rpm: \(rpm)")
            }
        }
    }

    /// Every reading changes how warm a few parts look. That mustn't cost more than one frame of RealityKit's.
    @Test func aNewGlowTakesOneFrame() async throws {
        let stage = try await stage("MacBookPro18,2", yaw: 28, pitch: 20), texture = try texture()
        stage.goInside()
        for _ in 0..<200 { stage.step(1.0 / 30) }
        try await settle(stage)
        let cool = try await picture(stage)
        stage.reading.temperatures = [.cpu: 100, .gpu: 95, .memory: 80]
        stage.step(0)
        #expect(!stage.isAirAlone(on: texture))
        let own = try await picture(stage)
        #expect(stage.isAirAlone(on: texture))
        stage.drawsAirAlone = false
        let whole = try await picture(stage), gap = try difference(own, whole)
        #expect(gap.average < 0.5 && gap.visible < 0.002, "\(gap)")
        #expect(try difference(cool, whole).average > gap.average * 2, "the glow should have changed")
    }

    /// A fan that fills a large window would take too much memory in every position.
    @Test func aHugeFanIsLeftToRealityKit() async throws {
        let stage = try await stage("Mac16,10", yaw: 28, pitch: 20)
        stage.goInside()
        for _ in 0..<200 { stage.step(1.0 / 30) }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: 5120, height: 3520, mipmapped: false)
        let large = try #require(MTLCreateSystemDefaultDevice()?.makeTexture(descriptor: descriptor))
        for _ in 0..<32 { _ = try await stage.picture(width: large.width, height: large.height) }
        #expect(!stage.isAirAlone(on: large))
        try await settle(stage)
    }

    /// A picture of how the Mac used to look would be worse than a slow one.
    @Test func startsOverWhenTheMacLooksDifferent() async throws {
        let stage = try await stage("MacBookPro18,2", yaw: 28, pitch: 20), texture = try texture()
        try await settle(stage)
        stage.background = Self.light
        #expect(!stage.isAirAlone(on: texture))
        try await settle(stage)
        await stage.show(nil)
        #expect(!stage.isAirAlone(on: texture))
        try await settle(stage)
        stage.orbit(dx: 40, dy: 0)
        stage.step(1.0 / 60)
        #expect(!stage.isAirAlone(on: texture))
        for _ in 0..<120 { stage.step(1.0 / 60) }
        try await settle(stage)
        // Memory got short, so the picture should be drawn smaller, and sharp again afterwards.
        for savesMemory in [true, false] {
            stage.savesMemory = savesMemory
            #expect(!stage.isAirAlone(on: texture))
            try await settle(stage)
            stage.savesMemory = savesMemory
            #expect(stage.isAirAlone(on: texture), "nothing changed")
        }
        stage.goInside()
        stage.step(1.0 / 60)
        #expect(!stage.isAirAlone(on: texture), "it's opening")
        for _ in 0..<200 { stage.step(1.0 / 60) }
        try await settle(stage)
        stage.reading.fans = stage.reading.fans.map { Fan(id: $0.id, rpm: 0, minimum: $0.minimum, maximum: $0.maximum) }
        for _ in 0..<400 { stage.step(1.0 / 60) }
        #expect(!stage.isAirAlone(on: texture), "the blades have stopped somewhere else")
        try await settle(stage)
    }

    /// The air must keep flowing at the same pace for weeks, without a jump.
    @Test func airNeverJumps() throws {
        let body = try #require(MacBodies.body(model: "MacBookPro18,2", marketingName: ""))
        let air = try #require(Airflow.bundles(in: body).first)
        #expect(air.strands.allSatisfy { ($0.pace * 256).rounded() == $0.pace * 256 })
        air.update(level: 1, warmth: 0, dt: 0.1)
        let step = air.breath.cycles
        var last = step, isWrapped = false
        for _ in 0..<2000 {
            air.update(level: 1, warmth: 0, dt: 0.1)
            if air.breath.cycles < last { isWrapped = true }
            for strand in air.strands.prefix(20) {
                func phase(_ cycles: Float) -> Float { (cycles * strand.pace).truncatingRemainder(dividingBy: 1) }
                let moved = (phase(air.breath.cycles) - phase(last) + 2).truncatingRemainder(dividingBy: 1)
                let wanted = (step * strand.pace).truncatingRemainder(dividingBy: 1)
                #expect(min(abs(moved - wanted), 1 - abs(moved - wanted)) < 0.001)
            }
            last = air.breath.cycles
        }
        #expect(isWrapped)
    }
}
