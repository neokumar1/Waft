import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import Waft

struct WallpaperTests {
    @Test(arguments: [
        ("/System/Library/CoreServices/DefaultDesktop.heic", true), ("/Library/Desktop Pictures/Lake.heic", true),
        ("/Users/me/Pictures/Lake.jpg", true), ("/Users/me/Library/Application Support/com.apple.mobileAssetDesktop/Lake.heic", true),
        ("/Users/me/Desktop/Lake.jpg", false), ("/Users/me/Documents/Lake.jpg", false), ("/Users/me/Downloads/Lake.jpg", false),
        ("/Users/me/Library/Mobile Documents/com~apple~CloudDocs/Lake.jpg", false), ("/Users/me/Library/Containers/com.example/Lake.jpg", false),
        ("/Users/me/Pictures/Photos Library.photoslibrary/originals/Lake.jpg", false), ("/Volumes/Photos/Lake.jpg", false),
    ])
    func neverMakesMacOSAskForPermission(_ path: String, isOpen: Bool) {
        #expect(Wallpaper.isOpen(URL(filePath: path), home: URL(filePath: "/Users/me")) == isOpen)
    }

    /// Writes a picture file the way Apple does, with a light and a dark version and a note about which is which.
    private func write(to file: URL, noteName: String, note: [String: Any]) throws {
        let destination = try #require(CGImageDestinationCreateWithURL(file as CFURL, UTType.tiff.identifier as CFString, 3, nil))
        let notes = CGImageMetadataCreateMutable()
        CGImageMetadataRegisterNamespaceForPrefix(notes, "http://ns.apple.com/namespace/1.0/" as CFString, "apple_desktop" as CFString, nil)
        let list = try PropertyListSerialization.data(fromPropertyList: note, format: .binary, options: 0)
        #expect(CGImageMetadataSetValueWithPath(notes, nil, "apple_desktop:\(noteName)" as CFString, list.base64EncodedString() as CFString))
        for gray in [0.5, 0.1, 0.9] {
            let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                                 bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
            context.setFillColor(CGColor(gray: gray, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
            CGImageDestinationAddImageAndMetadata(destination, try #require(context.makeImage()), notes, nil)
        }
        #expect(CGImageDestinationFinalize(destination))
    }

    @Test(arguments: ["apr", "solar"]) func followsLightAndDark(_ kind: String) async throws {
        let file = URL.temporaryDirectory.appending(path: "waft-\(UUID()).tiff")
        defer { try? FileManager.default.removeItem(at: file) }
        let versions = ["l": 2, "d": 1]
        try write(to: file, noteName: kind, note: kind == "apr" ? versions : ["ap": versions, "si": [["i": 0]]])
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        #expect(Wallpaper.version(in: source, isDark: false) == 2)
        #expect(Wallpaper.version(in: source, isDark: true) == 1)

        let light = try #require(Wallpaper(file: file, isDark: false)), dark = try #require(Wallpaper(file: file, isDark: true))
        #expect(light != dark, "a change of appearance has to load the other picture")
        #expect(await light.load() != nil)
    }

    @Test func aMissingFileIsNoPicture() async throws {
        let gone = try #require(Wallpaper(file: URL(filePath: "/Users/Shared/no-such-picture.heic"), isDark: false))
        #expect(await gone.load() == nil)
    }
}
