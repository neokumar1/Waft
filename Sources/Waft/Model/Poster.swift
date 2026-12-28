import AppKit
import Compression
import WaftCore
import WaftStage

/// A picture of the 3D Mac as the window opens with it, saved from last time. It's there in the
/// window's first frame, and the real one takes its place as soon as it's built.
///
/// It lives in Waft's own folder in Caches, which only this user can read and macOS may empty.
struct Poster {
    /// Everything the picture depends on. When any of it changes, Waft draws a new one.
    struct Scene: Codable, Equatable {
        var version = Project.version + " " + Project.build
        var mac: MacIdentity
        var wallpaper: String?
        /// In points.
        var size: CGSize
        var scale: Double
        /// See `MacStage.framing`.
        var framing: SIMD3<Float>
    }

    let scene: Scene
    let image: CGImage

    /// What's in the file. The pixels are packed without loss, so nothing changes when the 3D Mac
    /// takes over. They open in 5 ms, where the system's picture formats take 15 to 160.
    private struct Stored: Codable {
        var scene: Scene
        var width: Int
        var height: Int
        var pixels: Data
    }

    static let folder = URL.cachesDirectory.appending(path: Bundle.main.bundleIdentifier ?? "dev.waft.Waft")

    @MainActor static func file(isDark: Bool, in folder: URL = Self.folder) -> URL {
        folder.appending(path: "Opening \(isDark ? "dark" : "light")\(DebugState.variant).plist")
    }

    /// Nil if there isn't one yet, or it can't be read. Then the window opens without.
    init?(file: URL) {
        guard let data = try? Data(contentsOf: file), let stored = try? PropertyListDecoder().decode(Stored.self, from: data),
              (1...20_000).contains(stored.width), (1...20_000).contains(stored.height),
              let pixels = Self.unpack(stored.pixels, count: stored.width * stored.height * 4),
              let image = CGImage.stage(pixels, width: stored.width, height: stored.height) else { return nil }
        scene = stored.scene
        self.image = image
    }

    init(scene: Scene, image: CGImage) {
        self.scene = scene
        self.image = image
    }

    /// Into memory straight from the system, which gets all of it back as soon as the picture is gone.
    /// `NSData` can unpack too, but leaves 20 MB behind.
    private static func unpack(_ packed: Data, count: Int) -> Data? {
        guard let memory = mmap(nil, count, PROT_READ | PROT_WRITE, MAP_ANON | MAP_PRIVATE, -1, 0), memory != MAP_FAILED else { return nil }
        let pixels = Data(bytesNoCopy: memory, count: count, deallocator: .unmap)
        let written = packed.withUnsafeBytes { packed -> Int in
            guard let from = packed.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_decode_buffer(memory.assumingMemoryBound(to: UInt8.self), count, from, packed.count, nil, COMPRESSION_LZFSE)
        }
        return written == count ? pixels : nil
    }

    /// Takes a moment, so it happens away from the main thread.
    @concurrent func save(to file: URL) async throws {
        guard let raw = image.dataProvider?.data as Data? else { throw CocoaError(.fileWriteUnknown) }
        let pixels = try (raw as NSData).compressed(using: .lzfse) as Data
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .binary
        let data = try encoder.encode(Stored(scene: scene, width: image.width, height: image.height, pixels: pixels))
        let files = FileManager.default, mine = [FileAttributeKey.posixPermissions: 0o700]
        try files.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: mine)
        // Written beside the old one and then swapped, so there's never half a picture.
        let new = file.appendingPathExtension("new")
        try? files.removeItem(at: new)
        guard files.createFile(atPath: new.path, contents: data, attributes: [.posixPermissions: 0o600]) else { throw CocoaError(.fileWriteUnknown) }
        guard rename(new.path, file.path) == 0 else { throw CocoaError(.fileWriteUnknown) }
    }
}
