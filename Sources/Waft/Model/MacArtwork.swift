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

    /// The colour of a Mac that macOS has no picture of yet. Apple mostly keeps a colour's number from one year
    /// to the next, but some iMac numbers changed in 2024. So the newest relative that macOS does know decides.
    static func finish(of mac: MacIdentity) -> Finish {
        for model in relatives(of: mac) {
            var relative = mac
            relative.modelIdentifier = model
            guard let code = relative.deviceModelCodes.first, model != code, let type = type(code) else { continue }
            return .matching(artwork: type.identifier)
        }
        return .silver
    }

    /// Every Mac of the same family, such as all MacBook Pros, from the newest to the oldest.
    static func relatives(of mac: MacIdentity) -> [String] {
        guard let family = MacBodies.body(model: mac.modelIdentifier, marketingName: mac.marketingName)?.name.prefix(while: { $0 != "," && !$0.isNumber }) else { return [] }
        return MacBodies.all.filter { $0.name.hasPrefix(family) }.flatMap(\.models).sorted { generation($0) > generation($1) }
    }

    /// Names such as Mac14,2 came after names such as MacBookPro18,1, and their numbers started lower.
    private static func generation(_ model: String) -> Int {
        let name = model.prefix { $0 != "," }, number = Int(name.drop { !$0.isNumber }) ?? 0
        return name.dropFirst(3).first?.isNumber == true ? number + 100 : number
    }

    /// Unknown codes produce placeholder types that have no artwork.
    private static func type(_ code: String) -> UTType? {
        UTType(tag: code, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil).flatMap { $0.isDynamic ? nil : $0 }
    }
}
