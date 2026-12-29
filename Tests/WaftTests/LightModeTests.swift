import AppKit
import SwiftUI
import Testing
@testable import Waft
@testable import WaftStage

struct LightModeTests {
    private func mode(gigabytes: UInt64 = 16, isLowPower: Bool = false, heat: ProcessInfo.ThermalState = .nominal, isMemoryShort: Bool = false) -> LightMode {
        LightMode(memory: gigabytes << 30, isLowPower: isLowPower, heat: heat, isMemoryShort: isMemoryShort)
    }

    @Test func mostMacsGetEverything() {
        for heat in [ProcessInfo.ThermalState.nominal, .fair] {
            #expect(!mode(heat: heat).savesPower && !mode(heat: heat).savesMemory)
        }
    }

    @Test func savesPowerWhenItCounts() {
        #expect(mode(isLowPower: true).savesPower)
        #expect(mode(heat: .serious).savesPower && mode(heat: .critical).savesPower)
        #expect(!mode(isLowPower: true, heat: .critical).savesMemory)
    }

    @Test func savesMemoryWhenItCounts() {
        #expect(mode(gigabytes: 8).savesMemory && !mode(gigabytes: 12).savesMemory)
        #expect(mode(isMemoryShort: true).savesMemory && !mode(isMemoryShort: true).savesPower)
    }

    /// Windows that fill the screen of a MacBook Neo, both MacBook Airs, the 13- and 14-inch MacBook Pro and an iMac.
    @MainActor @Test(arguments: [(1408, 881), (1440, 900), (1470, 956), (1710, 1107), (1512, 982), (2240, 1260)])
    func largeWindowsNeedNoMoreThanTheFirstOne(_ width: Double, _ height: Double) throws {
        let model = StageModel(), view = StageNSView(model: model), layer = try #require(view.layer as? CAMetalLayer)
        view.setFrameSize(CGSize(width: width, height: height))
        let whole = CGSize(width: width * 2, height: height * 2)
        #expect(layer.drawableSize == whole && model.scale == 2, "Macs with more memory get every pixel")
        view.savesMemory = true
        let small = layer.drawableSize
        #expect(small.width * small.height <= Double(Enlarger.block) && small.width * small.height > Double(Enlarger.block) * 0.99)
        #expect(abs(small.width / small.height - width / height) < 0.003)
        #expect(try abs(#require(model.scale) * width - small.width) < 1, "The picture for the next opening has to match")
        // Memory isn't short any more.
        view.savesMemory = false
        #expect(layer.drawableSize == whole && model.scale == 2)
        // The window Waft opens with stays as sharp as ever.
        view.setFrameSize(CGSize(width: 1080, height: 740))
        view.savesMemory = true
        #expect(layer.drawableSize == CGSize(width: 2160, height: 1480) && model.scale == 2)
    }

    @MainActor @Test func rollingDigitsAreKeptOnlyWhereThereIsMemoryForThem() {
        final class Seen { var isLight: Bool? }
        struct Digits: View {
            let seen: Seen
            @Environment(\.contentTransitionAddsDrawingGroup) private var isLight
            var body: some View {
                seen.isLight = isLight
                return Text("2,150 rpm")
            }
        }
        for savesMemory in [false, true] {
            let seen = Seen()
            NSHostingView(rootView: Digits(seen: seen).modifier(RollingNumber(value: 2150, text: "2,150 rpm", savesMemory: savesMemory))).layoutSubtreeIfNeeded()
            #expect(seen.isLight == savesMemory)
        }
        // The app doesn't say which. GitHub's Mac is a small one.
        #expect(RollingNumber(value: 2150, text: "2,150 rpm").savesMemory == LightMode.isSmallMac)
    }
}
