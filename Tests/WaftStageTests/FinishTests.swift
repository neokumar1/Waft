import Testing
import UniformTypeIdentifiers
@testable import WaftStage

@Suite struct FinishTests {
    @Test(arguments: [
        ("com.apple.macbookpro-16-2021-silver", "silver"),
        ("com.apple.macbookpro-14-late-2023-2-space-black", "space-black"),
        // The year comes after the colour.
        ("com.apple.macbookpro-13-retina-touchid-space-gray-late-2020", "space-gray"),
        ("com.apple.macbookair-late-2020-gold", "gold"),
        ("com.apple.macbookair-13-2022-stardust", "stardust"),
        ("com.apple.macbookair-13-2025-sky-blue", "sky-blue"),
        ("com.apple.imac-2021-red", "red"),
        ("com.apple.imac-2023-yellow", "2023-yellow"),
        ("com.apple.imac-2024-yellow", "yellow"),
        ("com.apple.macbookneo-2026-citrus", "citrus"),
    ])
    func colourIsFoundInTheName(artwork: String, colour: String) {
        #expect(Finish.matching(artwork: artwork).name == colour)
    }

    @Test(arguments: [nil, "com.apple.macstudio-2025", "com.apple.macpro-2023-rackmount"])
    func macsWithoutAColourAreSilver(artwork: String?) {
        #expect(Finish.matching(artwork: artwork) == .silver)
    }

    /// Asks macOS for every colour of every Mac with Apple silicon, so a new one can't quietly turn silver.
    @Test func everyColourInMacOSIsKnown() {
        let pros = (17...18).flatMap { major in (1...4).map { "MacBookPro\(major),\($0)" } }
        let others = ["MacBookAir10,1", "iMac21,1", "iMac21,2", "Macmini9,1"]
        let macs = (13...18).flatMap { major in (1...16).map { "Mac\(major),\($0)" } }
        var found = 0
        for model in pros + others + macs {
            guard let plain = type(model) else { continue }
            for code in 0...20 {
                guard let artwork = type("\(model)@ECOLOR=\(code)"), artwork != plain, !artwork.hasSuffix("rackmount") else { continue }
                found += 1
                #expect(Finish.named(in: artwork) != nil, "\(artwork)")
            }
        }
        #expect(found > 50)
    }

    private func type(_ code: String) -> String? {
        let type = UTType(tag: code, tagClass: UTTagClass(rawValue: "com.apple.device-model-code"), conformingTo: nil)
        return type.flatMap { $0.isDynamic ? nil : $0.identifier }
    }
}
