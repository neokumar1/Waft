// Renders Macs to PNG files: WaftRender <folder> [name filter]

import AppKit
import CoreImage
import Metal
import WaftCore
import WaftStage

@MainActor
func snapshot(_ stage: MacStage, size: Int, to url: URL) async throws {
    guard let device = MTLCreateSystemDefaultDevice() else { throw CocoaError(.featureUnsupported) }
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: size * 8 / 5, height: size, mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .shared
    guard let texture = device.makeTexture(descriptor: descriptor) else { throw CocoaError(.featureUnsupported) }
    // Large scenes take a few frames to reach the GPU.
    for _ in 0..<12 {
        stage.step(1.0 / 60)
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            do { try stage.render(to: texture, dt: 1.0 / 60) { done.resume() } } catch { done.resume() }
        }
    }
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let bytes = texture.width * 4
    var data = Data(count: bytes * texture.height)
    data.withUnsafeMutableBytes {
        texture.getBytes($0.baseAddress!, bytesPerRow: bytes, from: MTLRegionMake2D(0, 0, texture.width, texture.height), mipmapLevel: 0)
    }
    let info = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue).union(.byteOrder32Little)
    let render = CGImage(width: texture.width, height: texture.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytes, space: space,
                         bitmapInfo: info, provider: CGDataProvider(data: data as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
    let canvas = CGContext(data: nil, width: texture.width, height: texture.height, bitsPerComponent: 8, bytesPerRow: 0, space: space,
                           bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let frame = CGRect(x: 0, y: 0, width: texture.width, height: texture.height)
    canvas.draw(render, in: frame)
    let png = NSBitmapImageRep(cgImage: canvas.makeImage()!).representation(using: .png, properties: [:])!
    try png.write(to: url)
}

/// The chip only changes how the package is drawn.
func chip(for body: MacBody) -> String {
    switch body.name {
    case let name where name.contains("Mac Pro"): "M2 Ultra"
    case let name where name.contains("Studio") || name.contains("14") || name.contains("16"): "M4 Max"
    default: "M4"
    }
}

let arguments = CommandLine.arguments
guard arguments.count > 1 else {
    print("Usage: WaftRender <folder> [name filter] [--stopping]")
    exit(EXIT_FAILURE)
}
let folder = URL(filePath: arguments[1])
let filter = arguments.count > 2 ? arguments[2] : ""
/// Draws the moments after the fans stop, to check that nothing jumps.
let drawsStopping = arguments.contains("--stopping")

Task { @MainActor in
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        for body in MacBodies.all where filter.isEmpty || body.name.contains(filter) {
            let stage = try await MacStage(body: body, finish: .matching(artwork: "-silver"), chip: chip(for: body), fanCount: body.fanCount)
            stage.reading = StageReading(
                temperatures: [.cpu: 78, .gpu: 64, .memory: 55, .battery: 33, .storage: 41],
                fans: (0..<body.fanCount).map { Fan(id: $0, rpm: 3600, minimum: 1500, maximum: 5500) }, watts: 45)
            let name = body.name.replacingOccurrences(of: " ", with: "-").lowercased()
            stage.background = CGColor(srgbRed: 0.95, green: 0.95, blue: 0.96, alpha: 1)
            for _ in 0..<90 { stage.step(1.0 / 30) }
            try await snapshot(stage, size: 900, to: folder.appending(path: "\(name)-outside.png"))
            stage.orbit(dx: 0, dy: 120)
            for _ in 0..<90 { stage.step(1.0 / 30) }
            try await snapshot(stage, size: 900, to: folder.appending(path: "\(name)-above.png"))
            stage.goInside()
            if drawsStopping {
                for _ in 0..<120 { stage.step(1.0 / 30) }
                stage.reading.fans = stage.reading.fans.map { Fan(id: $0.id, rpm: 0, minimum: $0.minimum, maximum: $0.maximum) }
                for index in 0..<6 {
                    try await snapshot(stage, size: 900, to: folder.appending(path: "\(name)-stopping-\(index).png"))
                    for _ in 0..<14 { stage.step(1.0 / 30) }
                }
                continue
            }
            for _ in 0..<120 { stage.step(1.0 / 30) }
            try await snapshot(stage, size: 900, to: folder.appending(path: "\(name)-inside.png"))
            stage.background = CGColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)
            try await snapshot(stage, size: 900, to: folder.appending(path: "\(name)-inside-dark.png"))
            stage.orbit(dx: -90, dy: -75)
            for _ in 0..<120 { stage.step(1.0 / 30) }
            try await snapshot(stage, size: 900, to: folder.appending(path: "\(name)-inside-low.png"))
            stage.goHome()
            for _ in 0..<120 { stage.step(1.0 / 30) }
            try await snapshot(stage, size: 900, to: folder.appending(path: "\(name)-dark.png"))
            // The left side, where a notebook's ports and vents are.
            stage.orbit(dx: 130, dy: -30)
            for _ in 0..<120 { stage.step(1.0 / 30) }
            try await snapshot(stage, size: 900, to: folder.appending(path: "\(name)-side-dark.png"))
            stage.background = CGColor(srgbRed: 0.95, green: 0.95, blue: 0.96, alpha: 1)
            try await snapshot(stage, size: 900, to: folder.appending(path: "\(name)-side.png"))
            let start = ContinuousClock.now
            for _ in 0..<600 { stage.step(1.0 / 30) }
            let each = (ContinuousClock.now - start) / .milliseconds(1) / 600
            print("\(body.name): \(stage.cost.pieces) pieces, \(stage.cost.triangles) triangles, \(each.formatted(.number.precision(.fractionLength(2)))) ms of CPU per frame before drawing")
        }
        exit(EXIT_SUCCESS)
    } catch {
        print("Failed: \(error)")
        exit(EXIT_FAILURE)
    }
}
RunLoop.main.run()
