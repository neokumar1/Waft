import AppKit
import Observation
import SwiftUI
import WaftCore
import WaftStage

/// Connects the 3D stage to SwiftUI. Labels change every frame while the camera
/// moves, so only the label layer observes them.
@MainActor @Observable
final class StageModel {
    private(set) var stage: MacStage?
    /// Without graphics to draw with, such as in a virtual machine, the window shows a picture instead.
    private(set) var hasFailed = false
    private(set) var labels: [StageLabel] = []
    private(set) var isInside = false
    /// Whether the Mac has run under its own name.
    private(set) var hidesHeader = false
    private(set) var selection: String?
    /// Asks the view to draw again after it has gone idle.
    @ObservationIgnored var wake: () -> Void = {}
    @ObservationIgnored private var wallpaper: Wallpaper?

    func load(body: MacBody, finish: Finish, mac: MacIdentity) async {
        guard stage == nil else { return }
        wallpaper = Wallpaper(on: NSApp.keyWindow?.screen, isDark: NSApp.effectiveAppearance.isDark)
        let new = try? await MacStage(body: body, finish: finish, chip: mac.chip, fanCount: mac.fanCount, wallpaper: wallpaper?.load())
        // If the window has closed in the meantime, nobody would ever free the scene again.
        guard !Task.isCancelled else { return }
        stage = new
        hasFailed = new == nil
    }

    /// macOS doesn't say when the wallpaper changes, so this is called whenever it might have.
    func updateWallpaper(on screen: NSScreen?, isDark: Bool) {
        let current = Wallpaper(on: screen, isDark: isDark)
        guard let stage, current != wallpaper else { return }
        wallpaper = current
        Task {
            let picture = await current?.load()
            // By now there may be a newer one.
            guard current == wallpaper else { return }
            await stage.show(picture)
            wake()
        }
    }

    /// Frees the scene, which is most of the app's memory, when the window closes.
    func unload() {
        if let old = stage { Task { await old.shrink() } }
        stage = nil
        labels = []
        isInside = false
        hidesHeader = false
        selection = nil
    }

    func toggleInside() {
        guard let stage else { return }
        if stage.rig.isInside { stage.goHome() } else { stage.goInside() }
        sync()
    }

    func focus(on id: String?) {
        guard let stage else { return }
        if let id, id != stage.selection { stage.focus(on: id) } else { stage.goHome(); stage.goInside() }
        sync()
    }

    func reset() {
        stage?.goHome()
        sync()
    }

    /// Copies camera state out of the stage, only when it has really changed.
    func sync() {
        guard let stage else { return }
        if isInside != stage.rig.isInside { isInside = stage.rig.isInside }
        if selection != stage.selection { selection = stage.selection }
        if hidesHeader != stage.hidesHeader { hidesHeader = stage.hidesHeader }
        wake()
    }

    func fit(_ room: StageRoom) {
        if stage?.fit(room) == true { sync() }
    }

    func updateLabels(size: CGSize) {
        guard let stage else { return }
        let next = stage.labels(in: size)
        guard next != labels else { return }
        let isSame = next.count == labels.count && zip(next, labels).allSatisfy {
            $0.id == $1.id && abs($0.point.x - $1.point.x) < 0.4 && abs($0.point.y - $1.point.y) < 0.4
        }
        if !isSame { labels = next }
    }
}
