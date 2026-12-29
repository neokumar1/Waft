import CoreGraphics
import Foundation
import Testing
import WaftCore
import WaftStage
@testable import Waft

/// The saved picture that Waft opens with.
@MainActor struct PosterTests {
    private let folder = URL.temporaryDirectory.appending(path: "waft-\(UUID())")
    private var file: URL { Poster.file(isDark: true, in: folder) }

    private func poster() throws -> Poster {
        let mac = MacIdentity(computerName: "My Mac", marketingName: "MacBook Pro (16-inch, 2021)", modelIdentifier: "MacBookPro18,2", chip: "M1 Max",
                              cpuCores: 10, gpuCores: 32, memoryGB: 32, fanCount: 2, colorCode: 1)
        let pixels = Data((0..<(40 * 30 * 4)).map { UInt8(truncatingIfNeeded: $0 &* 7) })
        let image = try #require(CGImage.stage(pixels, width: 40, height: 30))
        return Poster(scene: Poster.Scene(mac: mac, wallpaper: "Lake", size: CGSize(width: 20, height: 15), scale: 2, framing: [0.1, 0.2, 1]), image: image)
    }

    @Test func comesBackExactly() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        let old = try poster()
        try await old.save(to: file)
        // Saving again replaces it.
        try await old.save(to: file)
        let new = try #require(Poster(file: file))
        #expect(new.scene == old.scene)
        #expect(new.image.dataProvider?.data as Data? == old.image.dataProvider?.data as Data?)
        #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [file.lastPathComponent])
    }

    /// It can show the user's wallpaper and the name of their Mac.
    @Test func onlyTheUserCanReadIt() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        try await poster().save(to: file)
        func permissions(_ url: URL) throws -> Int? { try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int }
        #expect(try permissions(file) == 0o600)
        #expect(try permissions(folder) == 0o700)
    }

    @Test func damagedFilesAreIgnored() async throws {
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(Poster(file: file) == nil, "there is none yet")
        try await poster().save(to: file)
        let whole = try Data(contentsOf: file)
        for damaged in [Data(), whole.prefix(whole.count / 2), Data("not a picture".utf8), Data(repeating: 0xFF, count: whole.count)] {
            try damaged.write(to: file)
            #expect(Poster(file: file) == nil)
        }
        // The right shape, with too few pixels for its size.
        var list = try #require(try PropertyListSerialization.propertyList(from: whole, format: nil) as? [String: Any])
        for size in [41, 0, -1, Int.max] {
            list["width"] = size
            try PropertyListSerialization.data(fromPropertyList: list, format: .binary, options: 0).write(to: file)
            #expect(Poster(file: file) == nil)
        }
    }

    /// macOS's own picture stands in only while there's nothing else to see. Otherwise it would flash up whenever the window opens.
    @Test func anotherPictureStandsInOnlyWithoutOne() async throws {
        AccessibilityTests.startApp()
        let stage = StageModel(), poster = try poster()
        stage.prepare(with: poster)
        #expect(!stage.isEmpty)
        stage.unload()
        #expect(!stage.isEmpty, "the window is closed")
        stage.prepare(with: nil)
        #expect(stage.isEmpty, "the very first time")
        stage.didDraw()
        #expect(!stage.isEmpty && stage.isLive)
        stage.unload()
        // The saved one may show the Mac that everything was copied from.
        struct NotNeeded: Error {}
        var wasEmpty = false, mac = poster.scene.mac
        mac.modelIdentifier = "Mac16,1"
        stage.build = { _, _, _, _ in
            wasEmpty = stage.isEmpty
            throw NotNeeded()
        }
        stage.prepare(with: poster)
        await stage.load(body: try #require(MacBodies.body(model: "Mac16,1", marketingName: "")), finish: .matching(artwork: nil), mac: mac)
        #expect(wasEmpty && stage.poster == nil)
        // If the 3D Mac can't be drawn, the flat one takes over, but next time the saved one gets another chance.
        for _ in 1...2 {
            stage.unload()
            stage.prepare(with: poster)
            #expect(!stage.isEmpty, "two pictures on top of each other")
            await stage.load(body: try #require(MacBodies.body(model: "MacBookPro18,2", marketingName: "")), finish: .matching(artwork: nil), mac: poster.scene.mac)
            #expect(!wasEmpty && stage.isEmpty && stage.hasFailed)
        }
        // Waft has no 3D model for this one.
        stage.unload()
        stage.prepare(with: poster)
        stage.clear()
        #expect(stage.isEmpty && stage.poster == nil && !stage.canLookInside)
    }

    @Test func anythingItDependsOnMakesItOutOfDate() throws {
        let scene = try poster().scene
        let changes: [(inout Poster.Scene) -> Void] = [
            { $0.version = "0.8 1" }, { $0.mac.colorCode = 2 }, { $0.mac.modelIdentifier = "Mac16,1" }, { $0.wallpaper = "Hills" }, { $0.wallpaper = nil },
            { $0.size.width = 21 }, { $0.scale = 1 }, { $0.framing.x = 0 },
        ]
        for change in changes {
            var other = scene
            change(&other)
            #expect(other != scene)
        }
        #expect(Poster.file(isDark: true) != Poster.file(isDark: false))
    }
}
