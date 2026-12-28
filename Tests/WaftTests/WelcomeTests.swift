import Foundation
import Testing
@testable import Waft

@MainActor struct WelcomeTests {
    @Test func theFirstStepsAreShownOnce() throws {
        let settings = try TemporarySettings()
        defer { settings.remove() }
        #expect(!Preferences(defaults: settings.defaults).isWelcomed)
        Preferences(defaults: settings.defaults).isWelcomed = true
        #expect(Preferences(defaults: settings.defaults).isWelcomed)
    }

    @Test(arguments: ["menuBar", "smartWasOn", "acceptedModel"])
    func someoneWhoAlreadyUsesWaftIsLeftAlone(setting: String) throws {
        let settings = try TemporarySettings()
        defer { settings.remove() }
        settings.defaults.set("both", forKey: setting)
        #expect(Preferences(defaults: settings.defaults).isWelcomed)
    }

    @Test func theFirstStepSaysWhatMovesTheAir() {
        #expect(WelcomeCard.introduction("Mac Studio", fans: 2, isMoving: true) == "This is your Mac Studio, with the air its fans are moving right now. Drag to turn it.")
        #expect(WelcomeCard.introduction("Mac mini", fans: 1, isMoving: true) == "This is your Mac mini, with the air its fan is moving right now. Drag to turn it.")
        #expect(WelcomeCard.introduction("MacBook Pro", fans: 1, isMoving: false) == "This is your MacBook Pro. Drag to turn it.")
        #expect(WelcomeCard.introduction("MacBook Air", fans: 0, isMoving: false)
            == "This is your MacBook Air. It has no fan to control, but you can see how warm it gets inside. Drag to turn it.")
    }

    /// For example the sidebar, in the installer's copy or before the last step.
    @Test func choosingSomethingEarlyDoesNotSkipTheFirstSteps() throws {
        let settings = try TemporarySettings()
        defer { settings.remove() }
        Preferences(defaults: settings.defaults).showsTemperatures = true
        #expect(!Preferences(defaults: settings.defaults).isWelcomed)
    }

    @Test func waftKnowsWhereItRuns() {
        let home = URL(filePath: "/Users/someone")
        for (path, isReadOnly, isInstalled, isInstaller) in [
            ("/Applications/Waft.app", false, true, false),
            ("/Applications/Utilities/Waft.app", false, true, false),
            ("/Users/someone/Applications/Waft.app", false, true, false),
            ("/Users/someone/Downloads/Waft.app", false, false, false),
            ("/Volumes/Waft/Waft.app", true, false, true),
            ("/Volumes/My Disk/Applications/Waft.app", false, false, false),
            ("/private/var/folders/xy/T/AppTranslocation/0-1/d/Waft.app", true, false, true),
        ] {
            #expect(InstallerCleanup.isInstalled(URL(filePath: path), home: home) == isInstalled, "\(path)")
            #expect(InstallerCleanup.isInstaller(URL(filePath: path), isReadOnly: isReadOnly) == isInstaller, "\(path)")
        }
    }

    /// What hdiutil says about four images: Waft's, a simulator's, one that's open but has nothing to show, and one from a server.
    @Test func onlyOpenDiskImagesCanBeInstallers() throws {
        let list: [String: Any] = ["images": [
            ["image-path": "/Users/someone/Downloads/Waft 2.dmg", "system-entities": [["dev-entry": "/dev/disk4"], ["dev-entry": "/dev/disk5s1", "mount-point": "/Volumes/Waft 1"]]],
            ["image-path": "/Library/Developer/iOS.simruntime/iOS.asif", "system-entities": [["mount-point": "/Library/Developer/iOS"]]],
            ["image-path": "/Users/someone/Downloads/Other.dmg", "system-entities": [["dev-entry": "/dev/disk7"]]],
            ["image-path": "https://example.com/Remote.dmg", "system-entities": [["mount-point": "/Volumes/Remote"]]],
        ]]
        let data = try PropertyListSerialization.data(fromPropertyList: list, format: .xml, options: 0)
        #expect(InstallerCleanup.installers(in: data) == [.init(image: URL(filePath: "/Users/someone/Downloads/Waft 2.dmg"), disk: URL(filePath: "/Volumes/Waft 1"))])
        #expect(InstallerCleanup.installers(in: Data("nonsense".utf8)).isEmpty)
    }

    /// With a small image of its own, which it deletes again.
    @Test @concurrent nonisolated func theInstallerIsClosedAndCanBePutBack() async throws {
        let files = FileManager.default, folder = files.temporaryDirectory.appending(path: UUID().uuidString)
        let contents = folder.appending(path: "contents"), image = folder.appending(path: "Test \(UUID().uuidString).dmg"), disk = folder.appending(path: "disk")
        try files.createDirectory(at: contents, withIntermediateDirectories: true)
        try files.createDirectory(at: disk, withIntermediateDirectories: true)
        defer { try? files.removeItem(at: folder) }
        try Data("hello".utf8).write(to: contents.appending(path: "file"))
        for arguments in [["create", "-quiet", "-fs", "HFS+", "-srcfolder", contents.path, image.path], ["attach", "-quiet", "-nobrowse", "-noautoopen", "-mountpoint", disk.path, image.path]] {
            let tool = try Process.run(URL(filePath: "/usr/bin/hdiutil"), arguments: arguments)
            tool.waitUntilExit()
            try #require(tool.terminationStatus == 0)
        }
        let installer = try #require(await InstallerCleanup.openImages().first { $0.image.lastPathComponent == image.lastPathComponent })
        let place = try #require(await InstallerCleanup.remove(installer))
        defer { try? files.removeItem(at: place) }
        #expect(files.fileExists(atPath: place.path) && !files.fileExists(atPath: image.path))
        #expect(await !InstallerCleanup.openImages().contains(installer))
    }
}
