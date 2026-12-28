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
        guard let type = mac.deviceModelCodes.lazy.compactMap(Self.type).first else { return nil }
        image = NSWorkspace.shared.icon(for: type)
        finish = .matching(artwork: type.identifier)
    }

    /// The colour of a Mac that macOS has no picture of yet. Apple keeps a colour's number from one
    /// year to the next, so the newest relative that macOS does know tells which colour it is.
    static func finish(of mac: MacIdentity) -> Finish {
        let family = MacBodies.body(model: mac.modelIdentifier, marketingName: mac.marketingName)?.name.prefix { $0 != "," && !$0.isNumber }
        // Every design lists its Macs from the oldest to the newest.
        for model in MacBodies.all.filter({ family.map($0.name.hasPrefix) ?? false }).flatMap({ $0.models.reversed() }) {
            var relative = mac
            relative.modelIdentifier = model
            guard let code = relative.deviceModelCodes.first, model != code, let type = type(code) else { continue }
            return .matching(artwork: type.identifier)
        }
        return .silver
    }

    /// Unknown codes produce placeholder types that have no artwork.
    private static func type(_ code: String) -> UTType? {
        UTType(tag: code, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil).flatMap { $0.isDynamic ? nil : $0 }
    }
}
