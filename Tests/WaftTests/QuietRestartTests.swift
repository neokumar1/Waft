import Foundation
import Testing
import WaftCore
@testable import Waft

struct QuietRestartTests {
    @Test func waitsForAWholeQuietMinute() {
        var restart = QuietRestart()
        let start = ContinuousClock.now
        func due(_ seconds: Int, isQuiet: Bool = true) -> Bool { restart.isDue(isQuiet: isQuiet, now: start + .seconds(seconds)) }
        // Without a window there's nothing to give back.
        #expect(!due(0) && !due(600))
        restart.windowOpened()
        #expect(!due(1000) && !due(1059) && due(1060))
        // Any use in between starts the minute again.
        #expect(!due(1061, isQuiet: false) && !due(1062) && !due(1121) && due(1122))
        // One try, then not until the next window.
        restart.tried()
        #expect(!due(1123) && !due(9000))
        restart.windowOpened()
        #expect(!due(9001) && due(9061))
    }

    @Test func handsOverWhatItKnowsAndTidiesUp() throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "handover-\(UUID().uuidString)")
        let handover = Handover(samples: [Sample(date: .now, cpu: 61.5, gpu: nil, fanRPM: [1510, 1640], watts: 12)], highs: [("TC0P" as FourCC).raw: 88],
                                events: [.init(date: .now, event: .arrived(seconds: 3.2)), .init(date: .now, event: .problem(.refused)), .init(date: .now, event: .fans(.waft))], newer: "0.9.1",
                                fans: .init(mode: .manual, levels: [0.2, 0.8], smart: nil), change: FanChange(at: .now), problem: .refused, invitation: .macWorks)
        #expect(handover.save(to: file))
        #expect(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
        #expect(Handover.take(from: file) == handover)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        #expect(Handover.take(from: file) == nil)
        // An older version, replaced while it was running, says nothing about the fans.
        try Data(#"{"samples": [], "highs": [], "events": []}"#.utf8).write(to: file)
        #expect(Handover.take(from: file).map { $0.fans == nil } == true)
        // Something else in its place is thrown away, not trusted.
        try Data("{}".utf8).write(to: file)
        #expect(Handover.take(from: file) == nil && !FileManager.default.fileExists(atPath: file.path))
    }

    @Test func openingWaftShowsWhatWasChosen() {
        // The first time there's always a window, to say hello.
        #expect(AppDelegate.opensWindow(atLogin: false, staysInMenuBar: true, isWelcomed: false))
        #expect(!AppDelegate.opensWindow(atLogin: false, staysInMenuBar: true, isWelcomed: true))
        #expect(AppDelegate.opensWindow(atLogin: false, staysInMenuBar: false, isWelcomed: true))
        // Logging in and a fresh copy never bring one up.
        for stays in [true, false] {
            for isWelcomed in [true, false] {
                #expect(!AppDelegate.opensWindow(atLogin: true, staysInMenuBar: stays, isWelcomed: isWelcomed))
                #expect(!AppDelegate.opensWindow(atLogin: false, staysInMenuBar: stays, isWelcomed: isWelcomed, isContinued: true))
            }
        }
    }

    @MainActor @Test func theChoiceIsRemembered() throws {
        let settings = try TemporarySettings()
        defer { settings.remove() }
        let preferences = Preferences(defaults: settings.defaults)
        #expect(preferences.staysInMenuBar)
        preferences.staysInMenuBar = false
        #expect(!Preferences(defaults: settings.defaults).staysInMenuBar)
    }
}
