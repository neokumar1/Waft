// Turns a list of shots into a video: Macs, words and pictures that move along tracks, with real motion blur.
//
//     WaftRender --film shots.json out.mp4 [--shot name] [--at 3.5]

import AppKit
import Metal
import MetalKit
import RealityKit
import WaftCore
import WaftStage

struct Film: Decodable {
    var width: Int, height: Int
    var rate: Double?
    /// A font file for the words.
    var font: String?
    var shots: [Shot]

    /// Times are in seconds from the start of the film.
    struct Shot: Decodable {
        var name: String
        var start: Double, end: Double
        /// Red, green and blue from 0 to 255.
        var ground: [Double]
        /// How far the blur reaches, as a share of a frame.
        var shutter: Double?
        var layers: [Layer]
    }

    /// Exactly one of `mac`, `text`, `picture` and `clip`. Lengths are shares of the film's height, and 0, 0 is the middle.
    struct Layer: Decodable {
        /// A model such as Mac16,5.
        var mac: String?
        var finish: String?, chip: String?, fans: Int?, wallpaper: String?, part: String?
        /// How much of the full detail to draw, for Macs that stay small.
        var detail: Double?
        /// Words. Their `scale` is the size of the type.
        var text: String?, weight: Double?, colour: [Double]?, tracking: Double?
        /// Where `x` is: in the middle, or at the left edge.
        var align: String?
        var picture: String?
        /// A folder of numbered pictures. `frame` says which one to show.
        var clip: String?
        var from: Double?, to: Double?
        /// Lets what's behind a Mac show through around it, at twice the work.
        var cutout: Bool?
        /// Its own ground, for a Mac inside a lens.
        var ground: [Double]?
        /// What a Mac's screen shows. Lengths are shares of the screen's height here. With the tracks `lookx`, `looky` and `span`,
        /// the camera looks at a point on the screen, and `yaw` and `pitch` count from straight ahead.
        var screen: [Layer]?
        var tracks: [String: Track]
    }

    /// A value over time. Each key is a time, a value and how to get there.
    struct Track: Decodable {
        var keys: [(time: Double, value: Double, ease: String)]

        init(from decoder: any Decoder) throws {
            if let value = try? decoder.singleValueContainer().decode(Double.self) { keys = [(0, value, "linear")]; return }
            var list = try decoder.unkeyedContainer()
            keys = []
            while !list.isAtEnd {
                var key = try list.nestedUnkeyedContainer()
                try keys.append((key.decode(Double.self), key.decode(Double.self), key.isAtEnd ? "inout" : key.decode(String.self)))
            }
        }

        func value(at time: Double) -> Double {
            guard let next = keys.firstIndex(where: { $0.time > time }) else { return keys.last?.value ?? 0 }
            guard next > 0 else { return keys[0].value }
            let a = keys[next - 1], b = keys[next]
            return a.value + (b.value - a.value) * Self.ease(b.ease, (time - a.time) / (b.time - a.time))
        }

        private static func ease(_ name: String, _ t: Double) -> Double {
            switch name {
            case "linear": t
            case "hold": 0
            case "in": curve(0.7, 0, 0.84, 0, t)
            case "softin": curve(0.4, 0, 0.9, 0.5, t)
            case "out": curve(0.16, 1, 0.3, 1, t)
            case "softout": curve(0.23, 1, 0.32, 1, t)
            case "inout": curve(0.77, 0, 0.175, 1, t)
            case "smooth": curve(0.45, 0, 0.2, 1, t)
            default: preconditionFailure("There's no ease called \(name)")
            }
        }

        /// The curve CSS calls cubic-bezier.
        private static func curve(_ x1: Double, _ y1: Double, _ x2: Double, _ y2: Double, _ x: Double) -> Double {
            func at(_ a: Double, _ b: Double, _ u: Double) -> Double { 3 * a * u * (1 - u) * (1 - u) + 3 * b * u * u * (1 - u) + u * u * u }
            var low = 0.0, high = 1.0
            for _ in 0..<32 { let u = (low + high) / 2; if at(x1, x2, u) < x { low = u } else { high = u } }
            return at(y1, y2, (low + high) / 2)
        }
    }
}

@MainActor final class Camera {
    private struct Placement {
        var offset: SIMD2<Float>, size: SIMD2<Float>
        var ground: SIMD4<Float>, other: SIMD4<Float>
        var lens: SIMD4<Float>
        var fade: Float = 1, kind: Int32 = 0, weight: Float = 0, seed: Float = 0
        var turn = SIMD2<Float>(1, 0), drift = SIMD2<Float>.zero
    }

    private static func note(ground: SIMD4<Float> = .zero, weight: Float = 0, seed: Float = 0) -> Placement {
        Placement(offset: .zero, size: .one, ground: ground, other: .zero, lens: .zero, weight: weight, seed: seed)
    }

    private let film: Film
    private let device = MTLCreateSystemDefaultDevice()!
    private let queue: any MTLCommandQueue
    private let place: any MTLComputePipelineState, add: any MTLComputePipelineState, clear: any MTLComputePipelineState, develop: any MTLComputePipelineState
    private let scene: any MTLTexture, sum: any MTLTexture, print: any MTLTexture
    /// What layers go onto: the scene, or for a moment a Mac's screen.
    private var canvas: any MTLTexture
    private struct Screen { var canvas: any MTLTexture, glass: any MTLTexture, picture: LowLevelTexture, shown: Double? = nil }
    private var screens: [String: Screen] = [:]
    private let mount: any MTLComputePipelineState
    private var views: [Double: [any MTLTexture]] = [:]
    private var stages: [String: MacStage] = [:]
    private var pictures: [String: any MTLTexture] = [:], lastFrame: (path: String, texture: any MTLTexture)?
    private let rate: Double

    init(_ film: Film) throws {
        self.film = film
        rate = film.rate ?? 60
        queue = device.makeCommandQueue()!
        let library = try device.makeLibrary(source: Self.source, options: nil), device = device
        func pipeline(_ name: String) throws -> any MTLComputePipelineState { try device.makeComputePipelineState(function: library.makeFunction(name: name)!) }
        (place, add, clear, develop, mount) = try (pipeline("place"), pipeline("add"), pipeline("clear"), pipeline("develop"), pipeline("mount"))
        scene = Self.texture(device, .rgba32Float, film.width, film.height, .private)
        canvas = scene
        sum = Self.texture(device, .rgba32Float, film.width, film.height, .private)
        print = Self.texture(device, .bgra8Unorm, film.width, film.height, .shared)
        if let font = film.font { CTFontManagerRegisterFontsForURL(URL(filePath: font) as CFURL, .process, nil) }
    }

    private static func texture(_ device: any MTLDevice, _ format: MTLPixelFormat, _ width: Int, _ height: Int, _ mode: MTLStorageMode, shrinks: Bool = false) -> any MTLTexture {
        let size = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: format, width: width, height: height, mipmapped: shrinks)
        size.usage = [.shaderRead, .shaderWrite, .renderTarget]
        size.storageMode = mode
        return device.makeTexture(descriptor: size)!
    }

    /// Two views of a Mac. Twice as large as in the film, and made smaller afterwards, for clean edges.
    private func views(_ detail: Double) -> [any MTLTexture] {
        if let known = views[detail] { return known }
        let pair = (0..<2).map { _ in Self.texture(device, .bgra8Unorm_srgb, Int(Double(film.width) * 2 * detail), Int(Double(film.height) * 2 * detail), .private, shrinks: true) }
        views[detail] = pair
        return pair
    }

    /// Writes every shot, or only the ones with this name, one after another.
    func shoot(to url: URL, only name: String?) async throws {
        let ffmpeg = Process(), input = Pipe()
        ffmpeg.executableURL = URL(filePath: "/opt/homebrew/bin/ffmpeg")
        // Every frame stands for itself, so the film can be cut and searched anywhere.
        ffmpeg.arguments = ["-y", "-loglevel", "error", "-f", "rawvideo", "-pix_fmt", "bgra", "-s", "\(film.width)x\(film.height)", "-r", "\(rate)", "-i", "-",
                            "-vf", "scale=out_color_matrix=bt709:out_range=tv,format=yuv420p", "-c:v", "libx264", "-preset", "fast", "-crf", "9", "-g", "1",
                            "-colorspace", "bt709", "-color_primaries", "bt709", "-color_trc", "bt709", "-color_range", "tv", "-movflags", "+faststart", url.path]
        ffmpeg.standardInput = input
        try ffmpeg.run()
        for shot in film.shots where name == nil || shot.name == name {
            let start = ContinuousClock.now
            let first = Int((shot.start * rate).rounded()), last = Int((shot.end * rate).rounded())
            for frame in first..<last {
                try await draw(shot, at: Double(frame) / rate)
                try input.fileHandleForWriting.write(contentsOf: pixels())
                leave(shot, at: Double(frame + 1) / rate)
            }
            stages = [:]
            screens = [:]
            Swift.print("\(shot.name): \(last - first) frames in \((ContinuousClock.now - start).formatted(.units(allowed: [.seconds], width: .narrow)))")
        }
        try input.fileHandleForWriting.close()
        ffmpeg.waitUntilExit()
        guard ffmpeg.terminationStatus == 0 else { throw CocoaError(.fileWriteUnknown) }
    }

    /// One frame as a picture. Fans and air have run for a moment by then.
    func picture(at time: Double) async throws -> CGImage {
        guard let shot = film.shots.last(where: { $0.start <= time }) else { throw CocoaError(.fileNoSuchFile) }
        try await draw(shot, at: time)
        return CGImage.stage(pixels(), width: film.width, height: film.height)!
    }

    private func pixels() -> Data {
        var data = Data(count: film.width * film.height * 4)
        data.withUnsafeMutableBytes { print.getBytes($0.baseAddress!, bytesPerRow: film.width * 4, from: MTLRegionMake2D(0, 0, film.width, film.height), mipmapLevel: 0) }
        return data
    }

    /// Gives back the memory of Macs that don't come again in this shot.
    private func leave(_ shot: Film.Shot, at time: Double) {
        for (index, layer) in shot.layers.enumerated() where layer.mac != nil && layer.to ?? shot.end <= time {
            stages[key(shot, index)] = nil
            screens[key(shot, index)] = nil
        }
    }

    private func key(_ shot: Film.Shot, _ index: Int) -> String { shot.name + "/\(index)" }

    private func draw(_ shot: Film.Shot, at time: Double) async throws {
        let shutter = shot.shutter ?? 0.7
        let visible = shot.layers.enumerated().filter { ($0.element.from ?? shot.start) <= time + 1e-6 && time < ($0.element.to ?? shot.end) - 1e-6 }
        // As many exposures as the fastest thing needs to leave a smooth trail.
        let travel = visible.map { reach($0.element, from: time, to: time + shutter / rate) }.max() ?? 0
        let count = min(max(Int((travel / 5).rounded(.up)), 2), 24)
        try run { encoder in dispatch(encoder, clear, [sum], Self.note()) }
        for exposure in 0..<count {
            let now = time + shutter / rate * Double(exposure) / Double(count)
            let base = linear(shot.ground)
            try run { encoder in dispatch(encoder, clear, [scene], Self.note(ground: base)) }
            for (index, layer) in visible { try await draw(layer, key(shot, index), on: shot, at: now, elapsed: 1 / rate / Double(count), gap: shutter / rate / Double(count)) }
            try run { encoder in dispatch(encoder, add, [scene, sum], Self.note(weight: 1 / Float(count))) }
        }
        try run { encoder in dispatch(encoder, develop, [sum, print], Self.note(seed: Float(time.truncatingRemainder(dividingBy: 7)))) }
    }

    /// Roughly how many pixels a layer moves.
    private func reach(_ layer: Film.Layer, from start: Double, to end: Double) -> Double {
        func change(_ name: String) -> Double { layer.tracks[name].map { abs($0.value(at: end) - $0.value(at: start)) } ?? 0 }
        let height = Double(film.height)
        let place = max(change("x"), change("y")) * height, grow = change("scale") * height * 0.6
        let span = layer.tracks["span"]?.value(at: start) ?? 1, look = max(change("lookx"), change("looky")) * height / span
        let turn = max(change("yaw"), change("pitch")) * height * 0.009, near = max(change("distance") * 0.5, change("span") / span * 0.9) * height
        let spin = change("turn") * .pi / 180 * height * (layer.tracks["scale"]?.value(at: start) ?? 1) / 2
        return max(place, look, grow, turn, near, spin, change("lens") * height, change("lensx") * height)
    }

    private func draw(_ layer: Film.Layer, _ key: String, on shot: Film.Shot, at time: Double, elapsed: Double, gap: Double) async throws {
        func value(_ name: String, _ usual: Double) -> Float { Float(layer.tracks[name]?.value(at: time) ?? usual) }
        let fade = value("fade", 1)
        let height = Float(canvas.height), center = SIMD2(Float(canvas.width) / 2, height / 2), canvas = canvas
        let offset = center + SIMD2(value("x", 0), value("y", 0)) * height, scale = value("scale", 1)
        // From here to the next exposure, so that fast things leave a trail and not copies.
        let drift = SIMD2(Float(layer.tracks["x"]?.value(at: time + gap) ?? 0), Float(layer.tracks["y"]?.value(at: time + gap) ?? 0)) * height - (offset - center)
        let lens = SIMD4(center.x + value("lensx", 0) * height, center.y + value("lensy", 0) * height, layer.tracks["lens"] == nil ? Self.noLens : value("lens", 0) * height, value("bend", 0.115))
        guard let mac = layer.mac else {
            guard fade > 0.001 else { return }
            let picture = try layer.text.map { try words($0, layer) } ?? layer.clip.map { try self.frame(Int(value("frame", 0).rounded()), of: $0) } ?? self.picture(at: layer.picture!)
            var size = SIMD2(Float(picture.width), Float(picture.height))
            size *= scale * height / (layer.text == nil ? size.y : size.y / Self.lineHeight)
            let angle = value("turn", 0) * .pi / 180, place = place
            let middle = layer.align == "left" ? offset + SIMD2(size.x / 2 - Self.edge * scale * height, 0) : offset
            return try run { encoder in
                dispatch(encoder, place, [canvas, picture, picture],
                         Placement(offset: middle, size: size, ground: .zero, other: .zero, lens: lens, fade: fade, kind: 2, turn: [cos(angle), sin(angle)], drift: drift))
            }
        }
        let stage = if let known = stages[key] { known } else { try await prepare(mac, layer, key, on: shot, at: time) }
        show(layer, on: stage, at: time)
        try await light(layer, key, on: shot, at: time)
        stage.step(Float(elapsed * Double(value("rush", 1))))
        guard fade > 0.001 else { return }
        let views = self.views(layer.detail ?? 1), ground = layer.ground ?? shot.ground, isDark = ground[0] < 128, isCutout = layer.cutout == true
        // Against two grounds, whatever changes is see-through.
        let other: [Double] = isDark ? ground.map { $0 + 60 } : ground.map { $0 - 70 }
        stage.background = colour(ground)
        try await expose(stage, on: views[0])
        if isCutout {
            stage.background = colour(other)
            try await expose(stage, on: views[1])
        }
        let size = SIMD2(Float(canvas.width), height) * scale
        try run { encoder in
            dispatch(encoder, place, [canvas, views[0], views[isCutout ? 1 : 0]],
                     Placement(offset: offset, size: size, ground: linear(ground), other: linear(other), lens: lens, fade: fade, kind: isCutout ? 1 : 0, drift: drift))
        }
    }

    /// Builds a Mac and lets its fans and air run for a moment.
    private func prepare(_ mac: String, _ layer: Film.Layer, _ key: String, on shot: Film.Shot, at time: Double) async throws -> MacStage {
        guard let body = MacBodies.body(model: mac, marketingName: "") else { throw CocoaError(.keyValueValidation) }
        let paper = layer.wallpaper.flatMap { NSImage(contentsOfFile: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
        let stage = try await MacStage(body: body, finish: .matching(artwork: "-" + (layer.finish ?? "silver")), chip: layer.chip ?? "M4", fanCount: layer.fans ?? body.fanCount) { paper }
        stage.drawsAirAlone = false
        stage.background = colour(layer.ground ?? shot.ground)
        stages[key] = stage
        if layer.screen != nil, let (picture, glass) = try stage.lendScreen(scale: 10) {
            screens[key] = Screen(canvas: Self.texture(device, .rgba32Float, glass.width, glass.height, .private), glass: try keep(glass, as: "glass/" + mac), picture: picture)
            try await light(layer, key, on: shot, at: time)
        }
        show(layer, on: stage, at: time)
        for _ in 0..<150 { stage.step(1.0 / 30) }
        // Large scenes take a few frames to reach the graphics chip.
        for _ in 0..<12 { try await expose(stage, on: views(layer.detail ?? 1)[0]) }
        return stage
    }

    /// Draws what a Mac's screen shows. Once per frame of the film, as a real screen would, and what moves on it leaves a trail.
    private func light(_ layer: Film.Layer, _ key: String, on shot: Film.Shot, at time: Double) async throws {
        guard let layers = layer.screen, let screen = screens[key] else { return }
        let time = (time * rate + 1e-4).rounded(.down) / rate
        guard screen.shown != time else { return }
        screens[key]?.shown = time
        canvas = screen.canvas
        defer { canvas = scene }
        try run { encoder in dispatch(encoder, clear, [canvas], Self.note()) }
        for (index, layer) in layers.enumerated() where layer.from ?? shot.start <= time + 1e-6 && time < (layer.to ?? shot.end) - 1e-6 {
            try await draw(layer, "\(key)/\(index)", on: shot, at: time, elapsed: 0, gap: (shot.shutter ?? 0.7) / rate)
        }
        try mount(screen)
    }

    private func mount(_ screen: Screen) throws {
        let commands = queue.makeCommandBuffer()!, picture = screen.picture.replace(using: commands), encoder = commands.makeComputeCommandEncoder()!
        dispatch(encoder, mount, [screen.canvas, picture, screen.glass], Self.note())
        encoder.endEncoding()
        let blit = commands.makeBlitCommandEncoder()!
        blit.generateMipmaps(for: picture)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw error }
    }

    private func show(_ layer: Film.Layer, on stage: MacStage, at time: Double) {
        func value(_ name: String, _ usual: Double) -> Double { layer.tracks[name]?.value(at: time) ?? usual }
        let count = layer.fans ?? stage.body.fanCount, cpu = value("cpu", 62)
        stage.reading = StageReading(temperatures: [.cpu: cpu, .gpu: cpu - 6, .memory: 48, .battery: 32, .storage: 38],
                                     fans: (0..<count).map { Fan(id: $0, rpm: value("rpm", 4200), minimum: 1200, maximum: 5800) }, watts: value("watts", 40))
        if layer.tracks["span"] != nil {
            return stage.pose(screen: [Float(value("lookx", 0)), Float(value("looky", 0))], yaw: Float(value("yaw", 0)), pitch: Float(value("pitch", 0)), span: Float(value("span", 1)))
        }
        // With `size`, the view is this many millimetres high, so that Macs stand next to each other as large as they are.
        let distance = layer.tracks["size"].map { stage.distance(showing: Float($0.value(at: time))) } ?? Float(value("distance", 1))
        stage.pose(yaw: Float(value("yaw", 28)), pitch: Float(value("pitch", 20)), distance: distance, openness: Float(value("open", 0)),
                   depth: Float(value("depth", value("open", 0))), part: layer.part, closeness: Float(value("close", 0)))
    }

    private func expose(_ stage: MacStage, on texture: any MTLTexture) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, any Error>) in
            do { try stage.render(to: texture, dt: 1 / 60, completed: { done.resume() }) } catch { done.resume(throwing: error) }
        }
        shrink(texture)
    }

    /// Makes the smaller copies of a view that clean edges need.
    private func shrink(_ texture: any MTLTexture) {
        let commands = queue.makeCommandBuffer()!, blit = commands.makeBlitCommandEncoder()!
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        commands.commit()
    }

    // MARK: - Words and pictures

    /// Of the pictures words are kept in, as a multiple of the type's size.
    private static let lineHeight: Float = 1.5, edge: Float = 0.12

    private func words(_ text: String, _ layer: Film.Layer) throws -> any MTLTexture {
        let name = "words/\(text)/\(layer.weight ?? 600)/\(layer.colour ?? [])"
        if let picture = pictures[name] { return picture }
        let descriptor = CTFontDescriptorCreateWithAttributes([kCTFontFamilyNameAttribute: "Geist", kCTFontVariationAttribute: [0x77676874: layer.weight ?? 600]] as CFDictionary)
        func set(at size: CGFloat) throws -> (line: CTLine, bounds: CGRect) {
            let font = CTFontCreateWithFontDescriptor(descriptor, size, nil)
            guard CTFontCopyFamilyName(font) as String == "Geist" else { throw CocoaError(.featureUnsupported) }
            let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font, NSAttributedString.Key(kCTForegroundColorAttributeName as String): colour(layer.colour ?? [12, 12, 14]),
                NSAttributedString.Key(kCTKernAttributeName as String): size * (layer.tracking ?? -0.045)]))
            return (line, CTLineGetBoundsWithOptions(line, .useOpticalBounds))
        }
        // As tall as the frame at a scale of 1, so they stay sharp at any size on screen. A picture can't be
        // wider than 16,384 pixels, and a line that long is small on screen anyway.
        let tall = CGFloat(film.height) * 0.5
        let size = try min(tall, tall * 16_000 / (set(at: tall).bounds.width + 2 * tall * CGFloat(Self.edge)))
        let (line, bounds) = try set(at: size), edge = size * CGFloat(Self.edge)
        let width = Int(bounds.width + 2 * edge), height = Int(size * CGFloat(Self.lineHeight))
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.textPosition = CGPoint(x: edge, y: size * 0.395)
        CTLineDraw(line, context)
        return try keep(context.makeImage()!, as: name)
    }

    private func picture(at path: String) throws -> any MTLTexture {
        if let picture = pictures[path] { return picture }
        // Drawings have no size of their own.
        guard let image = NSImage(contentsOfFile: path) else { throw CocoaError(.fileReadNoSuchFile) }
        guard path.hasSuffix(".svg") else { return try keep(multiplied(image.cgImage(forProposedRect: nil, context: nil, hints: nil)!), as: path) }
        let height = 1024, width = Int(1024 * image.size.width / image.size.height)
        let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
        image.draw(in: CGRect(x: 0, y: 0, width: width, height: height))
        NSGraphicsContext.current = nil
        let picture = context.makeImage()!
        return try keep(picture, as: path)
    }

    /// Files keep their colours apart from how solid they are, and `place` wants them multiplied. Left as they are, soft edges would glow.
    private func multiplied(_ image: CGImage) -> CGImage {
        guard [.first, .last].contains(image.alphaInfo) else { return image }
        let space = image.colorSpace.flatMap { $0.model == .rgb ? $0 : nil } ?? CGColorSpace(name: CGColorSpace.sRGB)!
        let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4, space: space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return context.makeImage()!
    }

    private func frame(_ number: Int, of folder: String) throws -> any MTLTexture {
        let path = folder + String(format: "/%04d.png", number)
        if let lastFrame, lastFrame.path == path { return lastFrame.texture }
        let texture = try picture(at: path)
        pictures[path] = nil
        lastFrame = (path, texture)
        return texture
    }

    private func keep(_ image: CGImage, as name: String) throws -> any MTLTexture {
        let texture = try MTKTextureLoader(device: device).newTexture(cgImage: image, options: [.SRGB: false, .generateMipmaps: true, .allocateMipmaps: true])
        pictures[name] = texture
        return texture
    }

    // MARK: - Drawing

    private func colour(_ values: [Double]) -> CGColor { CGColor(srgbRed: values[0] / 255, green: values[1] / 255, blue: values[2] / 255, alpha: 1) }

    private func linear(_ values: [Double]) -> SIMD4<Float> {
        func light(_ value: Double) -> Float { Float(value <= 10.31475 ? value / 255 / 12.92 : pow((value / 255 + 0.055) / 1.055, 2.4)) }
        return SIMD4(light(values[0]), light(values[1]), light(values[2]), 1)
    }

    private func run(_ encode: (any MTLComputeCommandEncoder) -> Void) throws {
        let commands = queue.makeCommandBuffer()!, encoder = commands.makeComputeCommandEncoder()!
        encode(encoder)
        encoder.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        if let error = commands.error { throw error }
    }

    private func dispatch(_ encoder: any MTLComputeCommandEncoder, _ pipeline: any MTLComputePipelineState, _ textures: [any MTLTexture], _ placement: Placement) {
        encoder.setComputePipelineState(pipeline)
        for (index, texture) in textures.enumerated() { encoder.setTexture(texture, index: index) }
        var placement = placement
        encoder.setBytes(&placement, length: MemoryLayout<Placement>.stride, index: 0)
        encoder.dispatchThreads(MTLSize(width: textures[0].width, height: textures[0].height, depth: 1), threadsPerThreadgroup: MTLSize(width: 32, height: 16, depth: 1))
    }

    /// A radius of nothing hides a layer. This one shows all of it.
    private static let noLens: Float = -1e6
    private static let source = """
    #define NO_LENS -1e6
    #include <metal_stdlib>
    using namespace metal;
    struct Placement { float2 offset, size; float4 ground, other, lens; float fade; int kind; float weight, seed; float2 turn, drift; };
    static float3 light(float3 c) { return select(pow((c + 0.055) / 1.055, 2.4), c / 12.92, c <= 0.04045); }
    constexpr sampler smooth(filter::linear, mip_filter::linear, address::clamp_to_edge);

    kernel void clear(texture2d<float, access::write> out [[texture(0)]], constant Placement &p [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
        out.write(p.ground, at);
    }

    /// Lays a layer over the scene. Kind 0 fills its frame, 1 is cut out by its two grounds, and 2 is a picture with see-through parts.
    kernel void place(texture2d<float, access::read_write> scene [[texture(0)]], texture2d<float> view [[texture(1)]], texture2d<float> twin [[texture(2)]],
                      constant Placement &p [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
        float2 here = float2(at) + 0.5;
        float4 under = scene.read(at);
        float inLens = 1, rim = 0;
        float2 bent[3] = { here, here, here };
        if (p.lens.z > NO_LENS) {
            float2 away = (here - p.lens.xy) / max(p.lens.z, 0.001);
            float r = length(away);
            // Less than no bend is no glass, but a hole with a soft edge, which is that share of its height wide.
            float soft = max(-p.lens.w * scene.get_height(), 1.0);
            inLens = smoothstep(0, 1, saturate((p.lens.z - length(here - p.lens.xy)) / soft + 0.5));
            // The lens throws a soft shadow around it.
            under.rgb *= 1 - 0.20 * smoothstep(1.16, 0.98, length(here - p.lens.xy - float2(0, 0.03) * p.lens.z) / max(p.lens.z, 0.001)) * step(0.0, p.lens.w);
            if (inLens <= 0) { scene.write(under, at); return; }
            // Glass bends more towards its edge, and blue more than red.
            float curve = pow(r, 7.0);
            for (int i = 0; i < 3; i++) bent[i] = p.lens.xy + away * p.lens.z * (1 - max(p.lens.w, 0.0) * curve * (0.86 + 0.14 * i));
            float edge = smoothstep(0.93, 0.995, r);
            rim = edge * (0.10 + 0.55 * pow(saturate(dot(normalize(away + 1e-5), normalize(float2(-0.6, -0.8)))), 3.0) + 0.30 * pow(saturate(dot(normalize(away + 1e-5), normalize(float2(0.6, 0.8)))), 4.0)) * saturate(p.lens.w * 4);
        }
        float shrink = float(view.get_width()) / p.size.x;
        float lod = max(log2(shrink), 0.0);
        float4 a = 0, b = 0;
        float hem = clamp(1 - p.size.x / scene.get_width(), 0.0, 0.08), whole = hem > 0 ? 0 : 1;
        for (int i = 0; i < 3; i++) {
            float4 one = 0, two = 0;
            int steps = clamp(int(length(p.drift) / 1.5), 1, 12);
            for (int k = 0; k < steps; k++) {
                float2 from = bent[i] - p.offset - p.drift * k / steps;
                float2 uv = float2(from.x * p.turn.x + from.y * p.turn.y, from.y * p.turn.x - from.x * p.turn.y) / p.size + 0.5;
                bool isOutside = any(uv < 0) || any(uv > 1);
                float2 inside = min(uv, 1 - uv);
                if (hem > 0 && i == 1) whole += smoothstep(0, hem, min(inside.x, inside.y)) / steps;
                one += isOutside ? (p.kind == 2 ? 0 : p.ground) : view.sample(smooth, uv, level(lod));
                if (p.kind == 1) two += isOutside ? p.other : twin.sample(smooth, uv, level(lod));
            }
            one /= steps; two = p.kind == 1 ? two / steps : one;
            a[i] = one[i]; b[i] = two[i];
            if (i == 1) a.a = one.a;
        }
        float3 colour = a.rgb;
        float solid = 1;
        if (p.kind == 1) {
            float3 through = (a.rgb - b.rgb) / (p.ground.rgb - p.other.rgb);
            float see = saturate((through.r + through.g + through.b) / 3);
            // The renderer rounds, so almost clear is clear. It fades there, or the edge of a shadow would show.
            float raw = max(1 - see, 1e-5);
            solid = saturate((raw - 0.014) / 0.986);
            colour = max(a.rgb - see * p.ground.rgb, 0.0) * (solid / raw);
            // In a view smaller than the frame, a shadow would end in a straight line. It fades there, but the Mac doesn't.
            float kept = mix(whole, 1.0, smoothstep(0.15, 0.4, solid));
            solid *= kept;
            colour *= kept;
        } else if (p.kind == 2) {
            // Its colours are multiplied by how solid it is, as they're stored and not as light.
            solid = a.a;
            colour = solid > 0 ? light(saturate(a.rgb / solid)) * solid : 0;
        }
        colour += rim * (1 - colour);
        float amount = p.fade * inLens;
        scene.write(float4(under.rgb * (1 - solid * amount) + colour * amount, 1), at);
    }

    /// Puts a picture behind a screen's glass.
    kernel void mount(texture2d<float> scene [[texture(0)]], texture2d<float, access::write> screen [[texture(1)]], texture2d<float> glass [[texture(2)]], uint2 at [[thread_position_in_grid]]) {
        screen.write(float4(scene.read(at).rgb * glass.read(at).r, 1), at);
    }

    kernel void add(texture2d<float> scene [[texture(0)]], texture2d<float, access::read_write> sum [[texture(1)]], constant Placement &p [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
        sum.write(sum.read(at) + scene.read(at) * p.weight, at);
    }

    /// To the colours of a screen, with a grain too fine to see that keeps soft shadows from showing steps.
    kernel void develop(texture2d<float> sum [[texture(0)]], texture2d<float, access::write> print [[texture(1)]], constant Placement &p [[buffer(0)]], uint2 at [[thread_position_in_grid]]) {
        float3 light = saturate(sum.read(at).rgb);
        float3 shown = select(1.055 * pow(light, 1 / 2.4) - 0.055, light * 12.92, light <= 0.0031308);
        float grain = fract(52.9829189 * fract(dot(float2(at) + p.seed * 61.7, float2(0.06711056, 0.00583715)))) - 0.5;
        print.write(float4(shown + grain / 255, 1), at);
    }
    """
}

extension Camera {
    /// Films what's in a file.
    static func shoot(_ arguments: [String]) async throws {
        func option(_ name: String) -> String? { arguments.firstIndex(of: "--" + name).map { arguments[$0 + 1] } }
        // Waft's own wallpaper, as large as a 16-inch MacBook Pro's screen.
        if arguments[0] == "wallpaper" {
            return try NSBitmapImageRep(cgImage: MacStage.wallpaper(width: 3456, height: 2234)!).representation(using: .png, properties: [:])!.write(to: URL(filePath: arguments[1]))
        }
        let film = try JSONDecoder().decode(Film.self, from: Data(contentsOf: URL(filePath: arguments[0]))), out = URL(filePath: arguments[1])
        let camera = try Camera(film)
        guard let time = option("at").flatMap(Double.init) else { return try await camera.shoot(to: out, only: option("shot")) }
        let image = try await camera.picture(at: time)
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: out)
    }
}
