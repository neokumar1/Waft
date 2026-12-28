import AppKit
import ImageIO
import WaftStage

/// The picture on the user's desktop, for the 3D Mac's screen. Waft keeps no copy of the file. It can
/// be seen, as small as it is on that screen, in the picture Waft opens with. See `Poster`.
struct Wallpaper: Equatable {
    let file: URL
    private let modified: Date?
    /// Whether to use the file's dark version, if it has one.
    private let isDark: Bool
    /// Shows through pictures that don't fill the screen.
    private let backdrop: CGColor?

    /// Tells one picture from another.
    var stamp: String { "\(file.path) \(modified?.timeIntervalSince1970 ?? 0) \(isDark)" }

    /// Nil if macOS doesn't say which picture it is, or would ask for permission before Waft could read it.
    @MainActor init?(on screen: NSScreen?, isDark: Bool) {
        guard !DebugState.shows("private"), let screen = screen ?? .main,
              let file = NSWorkspace.shared.desktopImageURL(for: screen), Self.isOpen(file) else { return nil }
        let color = NSWorkspace.shared.desktopImageOptions(for: screen)?[.fillColor] as? NSColor
        self.init(file: file, isDark: isDark, backdrop: color?.cgColor)
    }

    init?(file: URL, isDark: Bool, backdrop: CGColor? = nil) {
        self.file = file.resolvingSymlinksInPath()
        guard Self.isOpen(self.file) else { return nil }
        self.isDark = isDark
        self.backdrop = backdrop
        modified = try? self.file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
    }

    /// False where reading a file makes macOS ask the user first. Nobody expects that question from a fan app.
    static func isOpen(_ file: URL, home: URL = .homeDirectory) -> Bool {
        let guarded = ["Desktop", "Documents", "Downloads", "Library/Mobile Documents", "Library/CloudStorage", "Library/Containers", "Library/Group Containers"]
            .map { home.appending(path: $0).path } + ["/Volumes"]
        let path = file.path
        return file.isFileURL && !path.contains(".photoslibrary/") && !guarded.contains { path.hasPrefix($0 + "/") }
    }

    /// Reads and shrinks the picture away from the main thread. A large one takes a fifth of a second.
    func load() async -> CGImage? {
        await Task.detached(priority: .userInitiated) { [file, isDark, backdrop] in
            guard let source = CGImageSourceCreateWithURL(file as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2000,
            ]
            let picture = CGImageSourceCreateThumbnailAtIndex(source, Self.version(in: source, isDark: isDark), options as CFDictionary)
            guard let picture, let backdrop, ![.none, .noneSkipFirst, .noneSkipLast].contains(picture.alphaInfo) else { return picture }
            return Self.fill(behind: picture, with: backdrop)
        }.value
    }

    /// Some files hold a light and a dark picture, and say which is which in a small property list.
    static func version(in source: CGImageSource, isDark: Bool) -> Int {
        let count = CGImageSourceGetCount(source)
        guard count > 1, let notes = CGImageSourceCopyMetadataAtIndex(source, 0, nil) else { return 0 }
        for kind in ["apr", "solar", "h24"] {
            guard let text = CGImageMetadataCopyStringValueWithPath(notes, nil, "apple_desktop:\(kind)" as CFString) as String?,
                  let data = Data(base64Encoded: text),
                  let list = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else { continue }
            // Pictures that follow the time of day name their light and dark ones one level down.
            let versions = list["ap"] as? [String: Any] ?? list
            if let index = versions[isDark ? "d" : "l"] as? Int, (0..<count).contains(index) { return index }
        }
        return 0
    }

    private static func fill(behind picture: CGImage, with color: CGColor) -> CGImage? {
        let frame = CGRect(x: 0, y: 0, width: picture.width, height: picture.height)
        let context = CGContext(data: nil, width: picture.width, height: picture.height, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        context?.setFillColor(color)
        context?.fill(frame)
        context?.draw(picture, in: frame)
        return context?.makeImage()
    }
}

extension NSAppearance {
    var isDark: Bool { bestMatch(from: [.aqua, .darkAqua]) == .darkAqua }
}
