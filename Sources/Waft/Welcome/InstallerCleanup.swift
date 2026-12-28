import AppKit

/// Offers to throw away the disk image Waft came in, once Waft is in the Applications folder.
///
/// macOS can't run anything when an installer's window closes, so Waft asks when its own window
/// closes, or when the welcome is done. It asks once for each version, and only about an image that's
/// open and holds this very copy of Waft.
enum InstallerCleanup {
    struct Installer: Equatable, Sendable {
        /// The file someone downloaded.
        var image: URL
        /// Where macOS shows what's in it.
        var disk: URL
    }

    /// Whether this copy is still in its installer. macOS may run it from a hidden place then.
    @MainActor static let isRunningFromInstaller = DebugState.shows("installer") || isInstaller(Bundle.main.bundleURL)

    /// Someone may well keep Waft on a disk of their own, but they can write to that one.
    static func isInstaller(_ app: URL, isReadOnly: Bool? = nil) -> Bool {
        if app.path.contains("/AppTranslocation/") { return true }
        return app.path.hasPrefix("/Volumes/") && isReadOnly ?? ((try? app.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly ?? false)
    }

    static func isInstalled(_ app: URL, home: URL = .homeDirectory) -> Bool {
        ["/Applications/", home.appending(path: "Applications").path + "/"].contains { app.path.hasPrefix($0) }
    }

    @MainActor static func offer(_ preferences: Preferences) async {
        guard !DebugState.isOn, preferences.cleanedUpAfter != Project.version, isInstalled(Bundle.main.bundleURL) else { return }
        // Finishing the welcome and closing the window right after must not ask twice.
        guard let installer = await find(), preferences.cleanedUpAfter != Project.version else { return }
        preferences.cleanedUpAfter = Project.version
        guard await ask(about: installer), await remove(installer) == nil else { return }
        // Then at least show where it is.
        NSWorkspace.shared.activateFileViewerSelecting([installer.image])
    }

    @MainActor private static func ask(about installer: Installer) async -> Bool {
        let alert = NSAlert()
        alert.messageText = "Move the Waft installer to the Trash?"
        alert.informativeText = "Waft is in your Applications folder now, so you don’t need “\(installer.image.lastPathComponent)” anymore."
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Keep").keyEquivalent = "\u{1b}"
        NSApp.activate()
        // Asked from inside a task, the question would hold up all of Waft's other tasks, and the
        // helper takes the fans away from an app that keeps quiet for ten seconds.
        return await withCheckedContinuation { answer in
            RunLoop.main.perform { MainActor.assumeIsolated { answer.resume(returning: alert.runModal() == .alertFirstButtonReturn) } }
        }
    }

    /// The image that holds this copy of Waft.
    @concurrent private static func find() async -> Installer? {
        // Nearly always there's none, and then this is all it takes.
        let disks = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil) ?? []
        guard disks.contains(where: { FileManager.default.fileExists(atPath: $0.appending(path: "Waft.app").path) }) else { return nil }
        guard let requirement = HelperInstaller.clientRequirement() else { return nil }
        return await openImages().first { HelperInstaller.isIntact($0.disk.appending(path: "Waft.app"), requirement: requirement) }
    }

    @concurrent static func openImages() async -> [Installer] {
        let list = Process(), output = Pipe()
        list.executableURL = URL(filePath: "/usr/bin/hdiutil")
        list.arguments = ["info", "-plist"]
        list.standardOutput = output
        list.standardError = FileHandle.nullDevice
        guard (try? list.run()) != nil, let found = try? output.fileHandleForReading.readToEnd() else { return [] }
        list.waitUntilExit()
        return installers(in: found)
    }

    /// The open disk images in what `hdiutil info -plist` says.
    static func installers(in list: Data) -> [Installer] {
        let list = try? PropertyListSerialization.propertyList(from: list, format: nil) as? [String: Any]
        return (list?["images"] as? [[String: Any]] ?? []).compactMap { image in
            let disks = image["system-entities"] as? [[String: Any]] ?? []
            guard let path = image["image-path"] as? String, path.hasPrefix("/"), path.lowercased().hasSuffix(".dmg"),
                  let disk = disks.lazy.compactMap({ $0["mount-point"] as? String }).first else { return nil }
            return Installer(image: URL(filePath: path), disk: URL(filePath: disk))
        }
    }

    /// Closes the image and puts it in the Trash, from where it can be put back.
    /// - Returns: Where it is now, or nil if macOS or the person didn't allow it.
    @concurrent static func remove(_ installer: Installer) async -> URL? {
        var place: NSURL?
        do {
            try NSWorkspace.shared.unmountAndEjectDevice(at: installer.disk)
            try FileManager.default.trashItem(at: installer.image, resultingItemURL: &place)
        } catch {
            return nil
        }
        return place as URL?
    }
}
