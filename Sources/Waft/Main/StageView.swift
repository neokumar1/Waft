import AppKit
import Metal
import QuartzCore
import SwiftUI
import WaftStage

/// The 3D Mac, drawn with Metal. Draws only while something is moving and the window can be seen.
/// Until there's a stage it shows the Mac as it looked last time.
struct StageView: NSViewRepresentable {
    let model: StageModel
    let stage: MacStage?
    let reading: StageReading
    let name: String
    @Environment(\.isStill) private var isStill

    func makeNSView(context: Context) -> StageNSView { StageNSView(model: model) }

    func updateNSView(_ view: StageNSView, context: Context) {
        stage?.reading = reading
        stage?.reduceMotion = isStill
        view.stage = stage
        view.setAccessibilityLabel("3D model of \(name)")
        view.wake()
    }

    static func dismantleNSView(_ view: StageNSView, coordinator: ()) { view.stop() }
}

final class StageNSView: NSView {
    private let model: StageModel
    var stage: MacStage? { didSet { if stage !== oldValue { updateBackground() } } }
    /// See `LightMode`.
    var savesMemory = false { didSet { if savesMemory != oldValue { updateDrawableSize() } } }
    private let metal = CAMetalLayer()
    private var poster: CALayer?
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    private var isRendering = false
    private var savesPower = false
    private var isPointerInside = false
    private var pressure: (any DispatchSourceMemoryPressure)?
    /// The first frame is drawn even if the window is covered, so it never looks empty.
    private var hasDrawn = false
    private var velocity = SIMD2<Float>.zero
    private var lastDrag: TimeInterval = 0
    private var didDrag = false
    private var settling: Task<Void, Never>?

    init(model: StageModel) {
        self.model = model
        super.init(frame: .zero)
        metal.device = MTLCreateSystemDefaultDevice()
        metal.pixelFormat = .bgra8Unorm_srgb
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.framebufferOnly = false
        metal.isOpaque = true
        metal.maximumDrawableCount = 3
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        metal.masksToBounds = true
        if let image = model.poster?.image {
            let poster = CALayer()
            poster.contents = image
            metal.addSublayer(poster)
            self.poster = poster
        }
        model.wake = { [weak self] in self?.wake() }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityHelp("Drag or use the arrow keys to turn it. Scroll, pinch, or press plus and minus to zoom.")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    override func makeBackingLayer() -> CALayer { metal }
    override var acceptsFirstResponder: Bool { true }
    override func becomeFirstResponder() -> Bool {
        // Outline the view only for people moving around with the keyboard.
        focusRingType = NSApp.currentEvent?.type == .keyDown ? .default : .none
        return super.becomeFirstResponder()
    }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var focusRingMaskBounds: NSRect { bounds.insetBy(dx: 4, dy: 4) }
    override func drawFocusRingMask() { NSBezierPath(roundedRect: focusRingMaskBounds, xRadius: 12, yRadius: 12).fill() }

    // MARK: - Drawing

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        NotificationCenter.default.removeObserver(self)
        stop()
        guard let window else { return }
        let link = displayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification,
                     NSWindow.didChangeScreenNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowChanged), name: name, object: window)
        }
        for name in [Notification.Name.NSProcessInfoPowerStateDidChange, ProcessInfo.thermalStateDidChangeNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(powerChanged), name: name, object: nil)
        }
        let pressure = DispatchSource.makeMemoryPressureSource(eventMask: [.normal, .warning, .critical], queue: .main)
        pressure.setEventHandler { [weak self] in MainActor.assumeIsolated { self?.windowChanged() } }
        pressure.activate()
        self.pressure = pressure
        updateBackground()
        windowChanged()
    }

    func stop() {
        link?.invalidate()
        link = nil
        pressure?.cancel()
        pressure = nil
        settling?.cancel()
    }

    private var isVisible: Bool { DebugState.isOn ? !DebugState.isCovered : window?.occlusionState.contains(.visible) == true }

    /// 60 frames a second while you're at it: the case is open, or the pointer is over the window. 30 when Waft is only
    /// somewhere to be seen. Half of that to save power, unless something moves too fast for so few.
    private func setFrameRate(for motion: StageMotion) {
        let isInFront = window?.isMainWindow == true || DebugState.shows("front")
        let isWatched = isInFront && (motion == .full || isPointerInside || stage?.rig.isInside == true)
        let rate = max((isWatched ? 60 : 30) / (savesPower ? 2 : 1), motion == .full ? 30 : 0) as Float
        guard link?.preferredFrameRateRange.preferred != rate else { return }
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: rate, preferred: rate)
    }

    func wake() {
        guard let link, link.isPaused, stage != nil, !hasDrawn || isVisible else { return }
        lastFrame = 0
        link.isPaused = false
    }

    @objc private func windowChanged() {
        guard window != nil, let link else { return }
        let light = LightMode(isMemoryShort: pressure.map { !$0.data.isDisjoint(with: [.warning, .critical]) } ?? false)
        savesPower = light.savesPower || DebugState.shows("saving")
        savesMemory = light.savesMemory || DebugState.shows("saving")
        updateWallpaper()
        // A window that's only just opening isn't covered.
        let isCovered = hasDrawn && !isVisible
        if model.isCovered != isCovered { model.isCovered = isCovered }
        if isCovered, savesMemory { stage?.rest() }
        if isVisible || !hasDrawn { wake() } else { link.isPaused = true }
    }

    /// Unlike the others, macOS sends these from a thread of its own.
    @objc private nonisolated func powerChanged() { Task { @MainActor in windowChanged() } }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        updateDrawableSize()
        guard let poster, let shown = model.poster?.scene.size, shown.height > 0 else { return }
        // The camera fits the height, so a window of another shape only shows more or less at the sides.
        let width = shown.width * size.height / shown.height
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        poster.frame = CGRect(x: (size.width - width) / 2, y: 0, width: width, height: size.height)
        CATransaction.commit()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        let scale = window?.backingScaleFactor ?? 2, whole = CGSize(width: max(bounds.width, 1) * scale, height: max(bounds.height, 1) * scale)
        // macOS enlarges it when it shows the window.
        let drawn = savesMemory ? MacStage.smallSize(for: whole) : whole
        metal.contentsScale = scale
        metal.drawableSize = drawn
        model.scale = scale * drawn.width / whole.width
        wake()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateBackground()
        updateWallpaper()
    }

    private func updateWallpaper() { model.updateWallpaper(on: window?.screen, isDark: effectiveAppearance.isDark) }

    private func updateBackground() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            stage?.background = NSColor.windowBackgroundColor.usingColorSpace(.sRGB)?.cgColor ?? .white
        }
        wake()
    }

    @objc private func frame(_ link: CADisplayLink) {
        guard let stage else { link.isPaused = true; return }
        guard !isRendering, bounds.width > 1, bounds.height > 1 else { return }
        let dt = lastFrame == 0 ? 1.0 / 60 : min(link.timestamp - lastFrame, 0.1)
        lastFrame = link.timestamp
        let motion = stage.step(Float(dt))
        setFrameRate(for: motion)
        model.updateLabels(size: bounds.size)
        guard let drawable = metal.nextDrawable() else { return }
        isRendering = true
        do {
            isRendering = try stage.render(on: drawable, dt: dt) { [weak self] in
                DispatchQueue.main.async { self?.finished() }
            }
        } catch {
            isRendering = false
        }
        if motion == .still || !isVisible { link.isPaused = true }
    }

    private func finished() {
        isRendering = false
        guard !hasDrawn else { return }
        hasDrawn = true
        // It may have been covered all along.
        windowChanged()
        model.didDraw()
        guard let poster else { return }
        CATransaction.begin()
        CATransaction.setAnimationDuration(0.2)
        CATransaction.setCompletionBlock { MainActor.assumeIsolated { poster.removeFromSuperlayer() } }
        poster.opacity = 0
        CATransaction.commit()
        self.poster = nil
    }

    // MARK: - Input

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        guard trackingAreas.isEmpty else { return }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { isPointerInside = true }
    override func mouseExited(with event: NSEvent) { isPointerInside = false }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        didDrag = false
        velocity = .zero
    }

    override func mouseDragged(with event: NSEvent) {
        let delta = SIMD2(Float(event.deltaX), Float(event.deltaY))
        if abs(delta.x) + abs(delta.y) > 1 { didDrag = true }
        let elapsed = Float(max(event.timestamp - lastDrag, 0.004))
        lastDrag = event.timestamp
        velocity = velocity * 0.6 + delta / elapsed * 0.4
        model.turn(delta)
        NSCursor.closedHand.set()
    }

    override func mouseUp(with event: NSEvent) {
        NSCursor.arrow.set()
        guard let stage else { return }
        if didDrag {
            if event.timestamp - lastDrag < 0.06 { stage.fling(vx: velocity.x, vy: velocity.y) }
        } else if event.clickCount == 2 {
            stage.goHome()
        } else if let id = stage.part(at: point(event), in: bounds.size) {
            model.focus(on: id)
        }
        model.sync()
    }

    override func scrollWheel(with event: NSEvent) {
        // Trackpads report points, mouse wheels report lines.
        let amount = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.004 : event.scrollingDeltaY * 0.06
        zoom(Float(exp(-amount)), isStep: !event.hasPreciseScrollingDeltas)
    }

    override func magnify(with event: NSEvent) { zoom(Float(1 / max(1 + event.magnification, 0.2))) }

    override func keyDown(with event: NSEvent) {
        guard let stage else { return super.keyDown(with: event) }
        switch event.specialKey {
        case .leftArrow: stage.orbit(dx: -30, dy: 0)
        case .rightArrow: stage.orbit(dx: 30, dy: 0)
        case .upArrow: stage.orbit(dx: 0, dy: 20)
        case .downArrow: stage.orbit(dx: 0, dy: -20)
        default:
            switch event.charactersIgnoringModifiers {
            case "+", "=": return zoom(0.85, isStep: true)
            case "-": return zoom(1.18, isStep: true)
            case "\u{1B}": stage.goHome()
            default: return super.keyDown(with: event)
            }
        }
        model.sync()
    }

    private func zoom(_ factor: Float, isStep: Bool = false) {
        // Fingers resting on a trackpad.
        guard factor != 1 else { return }
        stage?.zoom(by: factor)
        model.sync()
        settling?.cancel()
        settling = Task {
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            stage?.settle(after: isStep ? factor : nil)
            model.sync()
        }
    }

    private func point(_ event: NSEvent) -> CGPoint {
        let place = convert(event.locationInWindow, from: nil)
        return CGPoint(x: place.x, y: bounds.height - place.y)
    }
}
