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
    /// The Mac as it looked last time, to see and turn until the 3D one is there.
    private(set) var poster: Poster?
    /// Whether the 3D one has been drawn.
    private(set) var isLive = false
    /// Whether there's neither: the window opens for the very first time, or the 3D one can't be drawn.
    private(set) var isEmpty = false
    /// Whether other windows hide all of this one.
    var isCovered = false
    /// Without graphics to draw with, such as in a virtual machine, the window shows a picture instead.
    private(set) var hasFailed = false
    private(set) var labels: [StageLabel] = []
    private(set) var isInside = false
    /// Whether the Mac has run under its own name.
    private(set) var hidesHeader = false
    private(set) var selection: String?
    /// Asks the view to draw again after it has gone idle.
    @ObservationIgnored var wake: () -> Void = {}
    /// Whether the window looks as it will next time it opens, apart from the Mac.
    @ObservationIgnored var isAsOpened: () -> Bool = { true }
    @ObservationIgnored private var wallpaper: Wallpaper?
    /// The one that's on the Mac's screen by now.
    @ObservationIgnored private var shownWallpaper: Wallpaper?
    @ObservationIgnored private var mac: MacIdentity?
    @ObservationIgnored private var room: StageRoom?
    /// How far the picture was dragged, for the 3D Mac to catch up with.
    @ObservationIgnored private var turned = SIMD2<Float>.zero
    /// What the saved pictures show, dark and light.
    @ObservationIgnored private var saved: [Bool: Poster.Scene] = [:]
    @ObservationIgnored private var saving: Task<Void, Never>?

    /// Fails on a Mac without graphics, which tests can't be.
    @ObservationIgnored var build: (MacBody, Finish, MacIdentity, @escaping @Sendable () async -> CGImage?) async throws -> MacStage = {
        try await MacStage(body: $0, finish: $1, chip: $2.chip, fanCount: $2.fanCount, wallpaper: $3)
    }

    /// The window is about to appear.
    func prepare(with poster: Poster?) {
        guard stage == nil else { return }
        self.poster = poster
        isEmpty = poster == nil
        if let poster { saved[NSApp.effectiveAppearance.isDark] = poster.scene }
    }

    /// Leaves only macOS's picture, as for a Mac that's newer than Waft. A saved one can only show the Mac that everything was copied from.
    func clear() {
        unload()
        isEmpty = true
    }

    func load(body: MacBody, finish: Finish, mac: MacIdentity, reading: StageReading = StageReading()) async {
        // It turned out to be another Mac than last time.
        if stage != nil || poster.map({ $0.scene.mac.deviceModelCodes != mac.deviceModelCodes }) == true { clear() }
        self.mac = mac
        let picture = Wallpaper(on: NSApp.keyWindow?.screen, isDark: NSApp.effectiveAppearance.isDark)
        wallpaper = picture
        let new = try? await build(body, finish, mac) { await picture?.load() }
        // If the window has closed in the meantime, nobody would ever free the scene again.
        new?.reading = reading
        try? await new?.rehearse()
        guard !Task.isCancelled else { return }
        if let new {
            if let room { new.fit(room, from: poster?.scene.framing) }
            if isInside { new.goInside() }
            new.orbit(dx: turned.x, dy: turned.y)
        } else {
            (poster, isEmpty) = (nil, true)
        }
        stage = new
        shownWallpaper = picture
        hasFailed = new == nil
    }

    /// The 3D Mac can be seen from now on, in the same place as the picture.
    func didDraw() {
        withAnimation(.easeOut(duration: 0.35)) { isLive = true }
        DebugState.reached("3D Mac")
        (poster, isEmpty) = (nil, false)
        savePoster()
    }

    /// Keeps the picture for next time up to date. Waits for a quiet moment, and does nothing if
    /// the picture would come out the same.
    private func savePoster() {
        saving?.cancel()
        saving = Task(priority: .utility) {
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled, isLive, isAsOpened(), let stage, let mac, let room, room.size.width > 1, let scale else { return }
            let isDark = NSApp.effectiveAppearance.isDark
            let scene = Poster.Scene(mac: mac, wallpaper: shownWallpaper?.stamp, size: room.size, scale: scale, framing: stage.framing)
            guard scene != saved[isDark],
                  let image = try? await stage.openingPicture(width: Int(room.size.width * scale), height: Int(room.size.height * scale)) else { return }
            saved[isDark] = scene
            try? await Poster(scene: scene, image: image).save(to: Poster.file(isDark: isDark))
        }
    }

    /// Pixels to a point where the Mac is drawn.
    @ObservationIgnored var scale: Double?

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
            shownWallpaper = current
            wake()
            savePoster()
        }
    }

    /// Frees the scene, which is most of the app's memory, when the window closes.
    func unload() {
        saving?.cancel()
        if let old = stage { Task { await old.shrink() } }
        stage = nil
        poster = nil
        isLive = false
        isEmpty = false
        isCovered = false
        turned = .zero
        labels = []
        isInside = false
        hidesHeader = false
        selection = nil
    }

    /// Not with only a flat picture of a Mac that has no 3D model.
    var canLookInside: Bool { stage != nil || poster != nil }
    var insideTitle: String { isInside ? "Close Case" : "Look Inside" }

    func toggleInside() {
        guard let stage else { return isInside.toggle() }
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
        if isInside != stage.rig.isInside {
            isInside = stage.rig.isInside
            if !isInside { savePoster() }
        }
        if selection != stage.selection { selection = stage.selection }
        if hidesHeader != stage.hidesHeader { hidesHeader = stage.hidesHeader }
        wake()
    }

    func fit(_ room: StageRoom) {
        self.room = room
        if stage?.fit(room) == true { sync() }
        savePoster()
    }

    /// Turns the Mac, or remembers to if it's still a picture.
    func turn(_ delta: SIMD2<Float>) {
        if let stage { stage.orbit(dx: delta.x, dy: delta.y); sync() } else { turned += delta }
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
