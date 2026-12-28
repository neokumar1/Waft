// Renders Macs to PNG files. Run it without arguments to see how.

import AppKit
import WaftCore
import WaftStage

@MainActor
func snapshot(_ stage: MacStage, size: Int, to url: URL) async throws {
    // Large scenes take a few frames to reach the GPU.
    for _ in 0..<15 {
        stage.step(1.0 / 60)
        _ = try await stage.picture(width: size * 8 / 5, height: size, dt: 1.0 / 60)
    }
    stage.step(1.0 / 60)
    let image = try await stage.picture(width: size * 8 / 5, height: size, dt: 1.0 / 60)
    try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: url)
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
// An option at the end is missing its value.
if arguments.count > 3, arguments[1] == "--film", !arguments[arguments.count - 1].hasPrefix("--") {
    Task { @MainActor in
        do {
            try await Camera.shoot(Array(arguments.dropFirst(2)))
            exit(EXIT_SUCCESS)
        } catch {
            print("Failed: \(error)")
            exit(EXIT_FAILURE)
        }
    }
    RunLoop.main.run()
}
guard arguments.count > 1, !arguments[1].hasPrefix("--") else {
    print("""
    Usage: WaftRender <folder> [name] [options]
      name                 Only Macs whose name contains this.
      --view 28,20,1       One picture from an angle: yaw and pitch in degrees, and how far away.
      --finish space-gray  The colour of the case.
      --wallpaper <file>   The picture on the screen.
      --dark               A dark background, with --view.
      --model Mac15,3      The Mac with this identifier, exactly as it was sold.
      --fans 1             How many fans it has, for models that were sold with one or two.
      --select gpu         Selects a part, with --view. A wrong name lists the right ones.
      --size 900           The height of each picture.
      --whole              Draws the air with RealityKit too, to compare.
      --rpm 1700           The speed of the fans, which run from 1500 to 5500. 0 is off.
      --stopping           The moments after the fans stop, to check that nothing jumps.
    Or: WaftRender --film <shots.json> <film.mp4> [--shot name]
        WaftRender --film <shots.json> <picture.png> --at 3.5
      Filming needs ffmpeg from Homebrew, and the Geist font for words.
    """)
    exit(EXIT_FAILURE)
}
func option(_ name: String) -> String? {
    arguments.firstIndex(of: "--" + name).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
}
let folder = URL(filePath: arguments[1])
let filter = arguments.count > 2 && !arguments[2].hasPrefix("--") ? arguments[2] : ""
let drawsStopping = arguments.contains("--stopping")
let size = option("size").flatMap { Int($0) } ?? 900
let rpm = option("rpm").flatMap { Double($0) } ?? 3600
let views = option("view")?.split(separator: ",").compactMap { Float($0) }
let wallpaper = option("wallpaper").flatMap { NSImage(contentsOfFile: $0)?.cgImage(forProposedRect: nil, context: nil, hints: nil) }
let light = CGColor(srgbRed: 0.95, green: 0.95, blue: 0.96, alpha: 1), dark = CGColor(srgbRed: 0.11, green: 0.11, blue: 0.12, alpha: 1)

Task { @MainActor in
    do {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let bodies = option("model").map { model in MacBodies.body(model: model, marketingName: "").map { [$0] } ?? [] }
            ?? MacBodies.all.filter { filter.isEmpty || $0.name.localizedCaseInsensitiveContains(filter) }
        guard !bodies.isEmpty else {
            print("No Mac is called \(filter). Try one of these: \(MacBodies.all.map(\.name).joined(separator: "; "))")
            exit(EXIT_FAILURE)
        }
        for body in bodies {
            let fanCount = option("fans").flatMap { Int($0) } ?? body.fanCount
            let stage = try await MacStage(body: body, finish: .matching(artwork: "-" + (option("finish") ?? "silver")), chip: chip(for: body), fanCount: fanCount) { wallpaper }
            stage.reading = StageReading(
                temperatures: [.cpu: 78, .gpu: 64, .memory: 55, .battery: 33, .storage: 41],
                fans: (0..<fanCount).map { Fan(id: $0, rpm: rpm, minimum: 1500, maximum: 5500) }, watts: 45)
            stage.drawsAirAlone = !arguments.contains("--whole")
            let name = body.name.replacingOccurrences(of: " ", with: "-").lowercased()
            stage.background = light
            for _ in 0..<90 { stage.step(1.0 / 30) }
            if let views, views.count == 3 {
                stage.background = arguments.contains("--dark") ? dark : light
                stage.look(yaw: views[0], pitch: views[1], distance: views[2])
                if let part = option("select") {
                    guard stage.partIDs.contains(part) else {
                        print("The \(body.name) has no part called \(part). Try one of these: \(stage.partIDs.joined(separator: ", "))")
                        exit(EXIT_FAILURE)
                    }
                    stage.selection = part
                }
                for _ in 0..<40 { stage.step(1.0 / 30) }
                try await snapshot(stage, size: size, to: folder.appending(path: "\(name)-view.png"))
                continue
            }
            try await snapshot(stage, size: size, to: folder.appending(path: "\(name)-outside.png"))
            stage.orbit(dx: 0, dy: 120)
            for _ in 0..<90 { stage.step(1.0 / 30) }
            try await snapshot(stage, size: size, to: folder.appending(path: "\(name)-above.png"))
            stage.goInside()
            if drawsStopping {
                for _ in 0..<120 { stage.step(1.0 / 30) }
                stage.reading.fans = stage.reading.fans.map { Fan(id: $0.id, rpm: 0, minimum: $0.minimum, maximum: $0.maximum) }
                for index in 0..<6 {
                    try await snapshot(stage, size: size, to: folder.appending(path: "\(name)-stopping-\(index).png"))
                    for _ in 0..<14 { stage.step(1.0 / 30) }
                }
                continue
            }
            for _ in 0..<120 { stage.step(1.0 / 30) }
            try await snapshot(stage, size: size, to: folder.appending(path: "\(name)-inside.png"))
            stage.background = dark
            try await snapshot(stage, size: size, to: folder.appending(path: "\(name)-inside-dark.png"))
            stage.orbit(dx: -90, dy: -75)
            for _ in 0..<120 { stage.step(1.0 / 30) }
            try await snapshot(stage, size: size, to: folder.appending(path: "\(name)-inside-low.png"))
            stage.goHome()
            for _ in 0..<120 { stage.step(1.0 / 30) }
            try await snapshot(stage, size: size, to: folder.appending(path: "\(name)-dark.png"))
            // The left side, where a notebook's ports and vents are.
            stage.orbit(dx: 130, dy: -30)
            for _ in 0..<120 { stage.step(1.0 / 30) }
            try await snapshot(stage, size: size, to: folder.appending(path: "\(name)-side-dark.png"))
            stage.background = light
            try await snapshot(stage, size: size, to: folder.appending(path: "\(name)-side.png"))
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
