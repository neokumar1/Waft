import AppKit
import Testing
import WaftCore
@testable import Waft

@MainActor struct InterfaceTests {
    @Test func appearanceIsRemembered() throws {
        let settings = try TemporarySettings(), defaults = settings.defaults
        defer { settings.remove() }
        let preferences = Preferences(defaults: defaults)
        #expect(preferences.appearance == .automatic && preferences.appearance.name == nil)
        preferences.appearance = .dark
        #expect(Preferences(defaults: defaults).appearance == .dark)
        #expect(Appearance.dark.name == .darkAqua && Appearance.light.name == .aqua)
    }

    /// The numbers have to be there before the pointer can rest on a name.
    @Test func detailsAreReadyBeforeTheyAreAskedFor() async throws {
        let details = ComponentDetails()
        details.start()
        let start = ContinuousClock.now
        let parts: [SensorGroup] = [.cpu, .memory, .storage]
        // The limit only catches a hang. Other tests may be keeping the main thread busy.
        while parts.contains(where: { details.stats[$0] == nil }), .now - start < .seconds(20) { try await Task.sleep(for: .milliseconds(5)) }
        #expect(parts.allSatisfy { details.stats[$0] != nil })
        details.stop()
        #expect(details.stats.isEmpty)
    }

    @Test func labelsNeverCoverEachOther() {
        // The chip, graphics and memory sit almost on top of each other in the smallest window.
        let sets: [[CGPoint]] = [
            [CGPoint(x: 400, y: 260), CGPoint(x: 400, y: 272), CGPoint(x: 402, y: 300), CGPoint(x: 470, y: 430), CGPoint(x: 590, y: 390)],
            [CGPoint(x: 100, y: 100), CGPoint(x: 100, y: 100), CGPoint(x: 104, y: 101)],
        ]
        for points in sets {
            let size = CGSize(width: 92, height: LabelLayout.height)
            let offsets = LabelLayout.offsets(for: points, widths: points.map { _ in size.width })
            var frames: [CGRect] = []
            for (point, offset) in zip(points, offsets) {
                let origin = CGPoint(x: point.x + offset.width - size.width / 2, y: point.y + offset.height - size.height / 2)
                frames.append(CGRect(origin: origin, size: size))
            }
            for a in frames.indices {
                for b in frames.indices where b > a { #expect(!frames[a].insetBy(dx: 0, dy: 1).intersects(frames[b])) }
            }
        }
    }
}
