import AppKit
import Metal
import QuartzCore
import SwiftUI
import WaftStage

/// The 3D Mac, drawn with Metal. Draws only while something is moving and the window can be seen.
struct StageView: NSViewRepresentable {
    let model: StageModel
    let stage: MacStage
    let reading: StageReading
    let name: String
    @Environment(\.isStill) private var isStill

    func makeNSView(context: Context) -> StageNSView { StageNSView(model: model, stage: stage) }

    func updateNSView(_ view: StageNSView, context: Context) {
        stage.reading = reading
        stage.reduceMotion = isStill
        view.setAccessibilityLabel("3D model of \(name)")
        view.wake()
    }

    static func dismantleNSView(_ view: StageNSView, coordinator: ()) { view.stop() }
}

final class StageNSView: NSView {
    private let model: StageModel
    private let stage: MacStage
    private let metal = CAMetalLayer()
    private var link: CADisplayLink?
    private var lastFrame: CFTimeInterval = 0
    private var isRendering = false
    private var savesPower = false
    /// The first frame is drawn even if the window is covered, so it never looks empty.
    private var hasDrawn = false
    private var velocity = SIMD2<Float>.zero
    private var lastDrag: TimeInterval = 0
    private var didDrag = false

    init(model: StageModel, stage: MacStage) {
        self.model = model
        self.stage = stage
        super.init(frame: .zero)
        metal.device = MTLCreateSystemDefaultDevice()
        metal.pixelFormat = .bgra8Unorm_srgb
        metal.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        metal.framebufferOnly = false
        metal.isOpaque = true
        metal.maximumDrawableCount = 3
        wantsLayer = true
        layerContentsRedrawPolicy = .never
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
        guard let window else { return stop() }
        let link = displayLink(target: self, selector: #selector(frame(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.didBecomeMainNotification, NSWindow.didResignMainNotification,
                     NSWindow.didChangeScreenNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(windowChanged), name: name, object: window)
        }
        NotificationCenter.default.addObserver(self, selector: #selector(powerChanged), name: .NSProcessInfoPowerStateDidChange, object: nil)
        updateBackground()
        windowChanged()
    }

    func stop() {
        link?.invalidate()
        link = nil
    }

    private var isVisible: Bool { DebugState.isOn || window?.occlusionState.contains(.visible) == true }

    /// 60 frames a second while you're moving the Mac. For the air, only as many as its speed
    /// needs, and fewer while you're working in another app.
    private func setFrameRate(for motion: StageMotion) {
        let isInFront = window?.isMainWindow == true || DebugState.shows("front")
        let rate: Float = switch motion {
        case .full: savesPower ? 30 : 60
        case .brisk: isInFront ? 30 : 20
        case .gentle, .still: isInFront ? 20 : 15
        }
        guard link?.preferredFrameRateRange.preferred != rate else { return }
        link?.preferredFrameRateRange = CAFrameRateRange(minimum: rate / 2, maximum: rate, preferred: rate)
    }

    func wake() {
        guard let link, link.isPaused, !hasDrawn || isVisible else { return }
        lastFrame = 0
        link.isPaused = false
    }

    @objc private func windowChanged() {
        guard window != nil, let link else { return }
        savesPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        updateWallpaper()
        if isVisible || !hasDrawn { wake() } else { link.isPaused = true }
    }

    /// Unlike the others, macOS sends this one from a thread of its own.
    @objc private nonisolated func powerChanged() { Task { @MainActor in windowChanged() } }

    override func setFrameSize(_ size: NSSize) {
        super.setFrameSize(size)
        updateDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        let scale = window?.backingScaleFactor ?? 2
        metal.contentsScale = scale
        model.scale = scale
        metal.drawableSize = CGSize(width: max(bounds.width * scale, 1), height: max(bounds.height * scale, 1))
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
            stage.background = NSColor.windowBackgroundColor.usingColorSpace(.sRGB)?.cgColor ?? .white
        }
        wake()
    }

    @objc private func frame(_ link: CADisplayLink) {
        guard !isRendering, bounds.width > 1, bounds.height > 1 else { return }
        let dt = lastFrame == 0 ? 1.0 / 60 : min(link.timestamp - lastFrame, 0.1)
        lastFrame = link.timestamp
        let motion = stage.step(Float(dt))
        setFrameRate(for: motion)
        model.updateLabels(size: bounds.size)
        guard let drawable = metal.nextDrawable() else { return }
        isRendering = true
        nonisolated(unsafe) let target = drawable
        do {
            try stage.render(to: drawable.texture, dt: dt) { [weak self] in
                target.present()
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
        Opening.mark("drawn")
        model.didDraw()
    }

    // MARK: - Input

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
        stage.orbit(dx: delta.x, dy: delta.y)
        NSCursor.closedHand.set()
        model.sync()
    }

    override func mouseUp(with event: NSEvent) {
        NSCursor.arrow.set()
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
        zoom(Float(exp(-amount)))
    }

    override func magnify(with event: NSEvent) { zoom(Float(1 / max(1 + event.magnification, 0.2))) }

    override func keyDown(with event: NSEvent) {
        switch event.specialKey {
        case .leftArrow: stage.orbit(dx: -30, dy: 0)
        case .rightArrow: stage.orbit(dx: 30, dy: 0)
        case .upArrow: stage.orbit(dx: 0, dy: 20)
        case .downArrow: stage.orbit(dx: 0, dy: -20)
        default:
            switch event.charactersIgnoringModifiers {
            case "+", "=": return zoom(0.85)
            case "-": return zoom(1.18)
            case "\u{1B}": stage.goHome()
            default: return super.keyDown(with: event)
            }
        }
        model.sync()
    }

    private func zoom(_ factor: Float) {
        stage.zoom(by: factor)
        model.sync()
    }

    private func point(_ event: NSEvent) -> CGPoint {
        let place = convert(event.locationInWindow, from: nil)
        return CGPoint(x: place.x, y: bounds.height - place.y)
    }
}
