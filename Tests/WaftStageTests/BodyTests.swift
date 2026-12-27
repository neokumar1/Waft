import Foundation
import Testing
import WaftCore
@testable import WaftStage

private let files: [URL] = {
    let folder = Bundle.module(for: "Macs")
    return (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
        .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path } ?? []
}()

private extension Bundle {
    /// The files as they are in the project, so a broken one fails here instead of being skipped.
    static func module(for name: String) -> URL {
        URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/WaftStage/Resources/\(name)").standardizedFileURL
    }
}

@Suite struct BodyFiles {
    @Test(arguments: files) func isWellFormed(_ file: URL) throws {
        let body = try MacBodies.load(file)
        #expect(!body.models.isEmpty)
        #expect(Set(body.verified).isSubset(of: body.models))
        #expect(body.source.hasPrefix("https://support.apple.com/"))
        #expect(Set(body.parts.map(\.id)).count == body.parts.count, "part ids repeat")
        #expect(body.parts.filter { $0.kind == .chip }.count == 1)
        for part in body.parts {
            #expect(part.at.count == 3 && part.size.count == 3, "\(part.id)")
            #expect(part.path?.allSatisfy { $0.count == 2 } ?? true, "\(part.id)")
            #expect(part.size.allSatisfy { $0 > 0 }, "\(part.id)")
            #expect((part.kind == .fan || part.kind == .blower) == (part.fan != nil), "\(part.id)")
        }
        for flow in body.flows {
            #expect(flow.path.allSatisfy { $0.count == 3 })
            switch flow.shape ?? .stream {
            case .stream: #expect(flow.path.count >= 2)
            case .slot: #expect(flow.path.count == 2 && flow.out?.count == 3)
            case .ring: #expect(flow.path.count == 1 && flow.radius != nil)
            case .swirl: #expect(flow.path.count == 1 && flow.radius != nil)
            }
        }
    }

    @Test(arguments: files) func partsFitInside(_ file: URL) throws {
        let body = try MacBodies.load(file)
        for part in body.parts where part.path == nil && part.tilt == nil && part.roll == nil {
            #expect(abs(part.at[0]) + part.size[0] / 2 <= body.shell.width / 2, "\(part.id) is too wide")
            #expect(abs(part.at[2]) + part.size[2] / 2 <= body.shell.depth / 2, "\(part.id) is too deep")
            #expect(part.at[1] + part.size[1] <= body.shell.height, "\(part.id) is too tall")
        }
    }

    @Test(arguments: files) func everyFanMovesAir(_ file: URL) throws {
        let body = try MacBodies.load(file)
        let fans = Set(body.parts.compactMap(\.fan))
        #expect(fans == Set(0..<fans.count))
        for role in [MacBody.Flow.Role.intake, .exhaust] {
            #expect(Set(body.flows.filter { $0.role == role }.map { $0.fan ?? 0 }) == fans)
        }
    }

    /// Measured from an X-ray: the slots run from 64 to 85% of the way from hinge to front.
    @Test(arguments: ["macbook-pro-14", "macbook-pro-16", "macbook-pro-14-proled", "macbook-pro-16-proled"])
    func notebooksBreatheInNearTheFront(_ name: String) throws {
        let body = try MacBodies.load(#require(files.first { $0.lastPathComponent == "\(name).json" }))
        let depth = body.shell.depth
        let slots = body.flows.filter { $0.shape == .slot && $0.role == .intake }
        #expect(slots.count == 2)
        for slot in slots {
            let ends = slot.path.map { ($0[2] + depth / 2) / depth }
            #expect(ends.allSatisfy { (0.62...0.87).contains($0) }, "\(name): \(ends)")
            // There has to be an opening where the air goes in.
            let side: MacBody.Port.Side = slot.path[0][0] < 0 ? .left : .right
            #expect(body.ports.contains { $0.side == side && abs($0.at - (slot.path[0][2] + slot.path[1][2]) / 2) < 1 && $0.width > 40 })
        }
        // And everything warm leaves at the hinge.
        #expect(body.flows.filter { $0.shape == .slot && $0.role == .exhaust }.allSatisfy { flow in flow.path.allSatisfy { $0[2] < -depth / 2 + 2 } })
    }

    @Test func modelsAreListedOnce() throws {
        let models = try files.flatMap { try MacBodies.load($0).models }
        #expect(files.count == 14)
        #expect(Set(models).count == models.count)
    }
}

@Suite struct Lookup {
    @Test func usesTheModelIdentifierFirst() {
        #expect(MacBodies.body(model: "MacBookPro18,2", marketingName: "")?.name == "MacBook Pro 16-inch")
        #expect(MacBodies.body(model: "MacBookAir10,1", marketingName: "")?.shell.frontHeight != nil)
    }

    @Test(arguments: [
        ("MacBook Pro (14-inch, M9)", "MacBook Pro 14-inch"), ("MacBook Air (15-inch, M9)", "MacBook Air 15-inch"),
        ("MacBook Air (13-inch, M9)", "MacBook Air 13-inch"), ("Mac mini (2030)", "Mac mini, 2024 and later"),
        ("iMac (24-inch, 2030)", "iMac 24-inch"),
    ]) func fallsBackToTheName(_ marketing: String, _ expected: String) {
        #expect(MacBodies.body(model: "Mac99,1", marketingName: marketing)?.name == expected)
    }

    @Test func admitsWhenItDoesNotKnow() {
        #expect(MacBodies.body(model: "Mac99,1", marketingName: "Something new") == nil)
    }
}

@MainActor @Suite struct Stages {
    @Test(arguments: MacBodies.all.map(\.name)) func buildsAndCanBeExplored(_ name: String) async throws {
        let body = try #require(MacBodies.all.first { $0.name == name })
        let stage = try await MacStage(body: body, finish: .matching(artwork: nil), chip: "M4", fanCount: body.fanCount)
        let size = CGSize(width: 1000, height: 700)
        #expect(stage.cost.pieces < 80)
        #expect(stage.labels(in: size).isEmpty, "labels belong inside")

        stage.reduceMotion = true
        stage.goInside()
        stage.step(1)
        let labels = stage.labels(in: size)
        #expect(Set(["CPU", "GPU", "Memory"]).isSubset(of: labels.map(\.name)))
        #expect(labels.filter { $0.fan != nil }.count == body.fanCount)
        #expect(stage.partID(for: .cpu) == "cpu")

        stage.focus(on: "gpu")
        stage.step(1)
        let gpu = try #require(stage.labels(in: size).first { $0.id == "gpu" })
        #expect(abs(gpu.point.x - 500) < 120 && abs(gpu.point.y - 350) < 120, "the camera should centre what you pick")
    }

    @Test func onlyRealFansAreShown() async throws {
        let body = try #require(MacBodies.body(model: "MacBookPro18,2", marketingName: ""))
        let stage = try await MacStage(body: body, finish: .matching(artwork: nil), chip: "M4", fanCount: 1)
        stage.reduceMotion = true
        stage.goInside()
        stage.step(1)
        // The Mac decides how many fans there are, not the file.
        #expect(stage.labels(in: CGSize(width: 1000, height: 700)).filter { $0.fan != nil }.count == 1)
    }

    @Test func drawingStopsWhenNothingMoves() async throws {
        let body = try #require(MacBodies.body(model: "MacBookPro18,2", marketingName: ""))
        let stage = try await MacStage(body: body, finish: .matching(artwork: nil), chip: "M1 Max", fanCount: 2)
        #expect(stage.step(0.03) == .still)
        stage.reading.fans = (0..<2).map { Fan(id: $0, rpm: 1500, minimum: 1500, maximum: 5500) }
        #expect(stage.step(0.03) == .full, "speeding up deserves the full frame rate")
        for _ in 0..<150 { stage.step(0.03) }
        #expect(stage.step(0.03) == .ambient)
        stage.orbit(dx: 40, dy: 0)
        #expect(stage.step(0.03) == .full)
        stage.reduceMotion = true
        stage.step(0.03)
        #expect(stage.step(0.03) == .still)
    }
}

@MainActor @Suite struct Accuracy {
    @Test func screensFitInsideTheirLids() throws {
        for body in MacBodies.all where body.kind == .laptop {
            let screen = try #require(body.shell.screen, "\(body.name) has no screen size")
            let border = (body.shell.width - screen[0]) / 2
            #expect(border > 3 && border < 12, "\(body.name)")
            #expect(screen[1] + border < body.shell.depth - 6, "\(body.name)")
        }
    }

    @Test(arguments: [("MacBookPro18,2", MacBody.Cutout.notch), ("Mac17,8", .notch), ("Mac18,1", .notch), ("Mac17,10", .island), ("Mac17,13", .island)])
    func onlyThePROLEDModelsHaveAnIsland(model: String, cutout: MacBody.Cutout) {
        #expect(MacBodies.body(model: model, marketingName: "")?.shell.cutout == cutout)
    }

    @Test func aStoppedFanCoastsInsteadOfCutting() async throws {
        let body = try #require(MacBodies.body(model: "MacBookPro18,2", marketingName: ""))
        let stage = try await MacStage(body: body, finish: .matching(artwork: nil), chip: "M1 Max", fanCount: 2)
        func fans(_ rpm: Double) -> [Fan] { (0..<2).map { Fan(id: $0, rpm: rpm, minimum: 1499, maximum: 5348) } }
        stage.reading.fans = fans(5348)
        for _ in 0..<200 { stage.step(1.0 / 30) }
        stage.reading.fans = fans(0)
        var frames = 0
        while stage.step(1.0 / 30) != .still, frames < 300 { frames += 1 }
        // Between one and eight seconds: long enough to see, short enough to be done.
        #expect(frames > 30 && frames < 240)
    }
}
