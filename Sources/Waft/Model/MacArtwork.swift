import AppKit
import UniformTypeIdentifiers
import WaftCore
import WaftStage

/// Apple's own picture of this Mac in its real colour, looked up in the CoreTypes
/// bundle that ships with macOS. Never copied into Waft.
@MainActor
struct MacArtwork {
    let image: NSImage
    let finish: Finish

    init?(mac: MacIdentity) {
        let types = mac.deviceModelCodes.compactMap { code in
            UTType(tag: code, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil)
        }
        // Unknown codes produce placeholder types that have no artwork.
        guard let type = types.first(where: { !$0.isDynamic }) else { return nil }
        image = NSWorkspace.shared.icon(for: type)
        finish = .matching(artwork: type.identifier)
    }
}
