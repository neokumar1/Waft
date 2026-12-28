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

    @Test func waftKnowsWhereItRuns() {
        let home = URL(filePath: "/Users/someone")
        for (path, isInstalled, isInstaller) in [
            ("/Applications/Waft.app", true, false),
            ("/Applications/Utilities/Waft.app", true, false),
            ("/Users/someone/Applications/Waft.app", true, false),
            ("/Users/someone/Downloads/Waft.app", false, false),
            ("/Volumes/Waft/Waft.app", false, true),
            ("/private/var/folders/xy/T/AppTranslocation/0-1/d/Waft.app", false, true),
        ] {
            #expect(InstallerCleanup.isInstalled(URL(filePath: path), home: home) == isInstalled, "\(path)")
            #expect(InstallerCleanup.isInstaller(URL(filePath: path)) == isInstaller, "\(path)")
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
}
