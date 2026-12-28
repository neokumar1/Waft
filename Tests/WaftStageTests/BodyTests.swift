import Foundation
import RealityKit
import simd
import Testing
import WaftCore
@testable import WaftStage

private let files: [URL] = {
    let folder = Bundle.module(for: "Macs")
    return (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil))?
        .filter { $0.pathExtension == "json" }.sorted { $0.path < $1.path } ?? []
}()

private extension Bundle {
    /// The files as they are in the project, so a broken one fails here instead of being skipped.
    static func module(for name: String) -> URL {
        URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../../Sources/WaftStage/Resources/\(name)").standardizedFileURL
    }
}

private extension NotebookBase {
    /// The free height inside at a point, from the floor to the underside of the deck.
    func room(at point: SIMD2<Float>) -> ClosedRange<Float> {
        let fromEdge = SIMD2(width, depth) / 2 - abs(point)
        let inset = all(fromEdge .< radius) ? radius - length(radius - fromEdge) : fromEdge.min()
        // The floor is a stack of rings. How far in is each, and how high where it passes closest?
        let rings = lining().map { ring in
            let closest = ring.min { distance([$0.x, $0.z], point) < distance([$1.x, $1.z], point) }!
            return (inset: width / 2 - ring.map(\.x).max()!, height: closest.y)
        }
        var floor = rings[0].height
        for (inner, outer) in zip(rings, rings.dropFirst()) where inset < inner.inset {
            floor = outer.height + (inner.height - outer.height) * max(inset - outer.inset, 0) / (inner.inset - outer.inset)
        }
        let deck = top - slope * (point.y + depth / 2) - 1.8
        return min(floor, deck)...deck
    }
}

@Suite struct BodyFiles {
    @Test(arguments: files) func isWellFormed(_ file: URL) throws {
        let body = try MacBodies.load(file)
        #expect(!body.models.isEmpty)
        #expect(Set(body.verified).isSubset(of: body.models))
        #expect(body.source.hasPrefix("https://support.apple.com/"))
        #expect(Set(body.parts.map(\.id)).count == body.parts.count, "part ids repeat")
        #expect(body.parts.filter { $0.kind == .chip }.count == 1)
        for part in body.parts {
            #expect(part.at.count == 3 && part.size.count == 3, "\(part.id)")
            #expect(part.path?.allSatisfy { $0.count == 2 } ?? true, "\(part.id)")
            #expect(part.size.allSatisfy { $0 > 0 }, "\(part.id)")
            #expect(part.cells?.allSatisfy { $0.count == 4 } ?? true, "\(part.id)")
            #expect(part.arc.map { $0.count == 4 } ?? true, "\(part.id)")
            #expect(part.kind.isFan == (part.fan != nil), "\(part.id)")
        }
        for flow in body.flows {
            #expect(flow.path.allSatisfy { $0.count == 3 })
            switch flow.shape ?? .stream {
            case .stream: #expect(flow.path.count >= 2)
            case .slot: #expect(flow.path.count == 2 && flow.out?.count == 3)
            case .ring: #expect(flow.path.count == 1 && flow.radius != nil)
            case .swirl: #expect(flow.path.count == 1 && flow.radius != nil)
            case .spread: #expect(flow.path.count == 2 && flow.radius != nil)
            }
            #expect(flow.arc.map { $0.count == 2 } ?? true)
        }
    }

    /// In a desktop Mac the fans often lie over the chip. What you can pick has to stay reachable.
    @Test(arguments: files) func nothingHidesAPartYouCanPick(_ file: URL) throws {
        let body = try MacBodies.load(file)
        guard body.kind == .box else { return }
        let opensBelow = body.cover == .bottom
        for part in body.parts where part.label != nil || part.kind == .chip {
            for other in body.parts where other.id != part.id && other.path == nil && other.cells == nil && other.arc == nil {
                let covers = abs(other.at[0] - part.at[0]) < other.size[0] / 2 && abs(other.at[2] - part.at[2]) < other.size[2] / 2
                let isNearer = opensBelow ? other.at[1] < part.at[1] : other.at[1] > part.at[1]
                #expect(!covers || !isNearer || other.above == true, "\(other.id) hides \(part.id)")
            }
        }
    }

    /// Air can only come and go where the case has holes.
    @Test(arguments: files) func airMovesThroughVents(_ file: URL) throws {
        let body = try MacBodies.load(file), shell = body.shell
        let half = SIMD2(shell.width, shell.depth) / 2
        var openings = body.ports.filter { [nil, .vent].contains($0.plug) }.map { port -> (SIMD3<Float>, SIMD3<Float>) in
            let along = port.width / 2, up = port.height / 2
            return switch port.side {
            case .front: ([port.at - along, port.y - up, half.y], [port.at + along, port.y + up, half.y])
            case .back: ([port.at - along, port.y - up, -half.y], [port.at + along, port.y + up, -half.y])
            case .right: ([half.x, port.y - up, port.at - along], [half.x, port.y + up, port.at + along])
            default: ([-half.x, port.y - up, port.at - along], [-half.x, port.y + up, port.at + along])
            }
        }
        if let grille = shell.grille {
            let bottom = shell.height - (shell.panelHeight ?? 0)
            openings.append(body.kind == .display ? ([grille[2] - grille[0] / 2, bottom, -grille[1] / 2], [grille[2] + grille[0] / 2, bottom, grille[1] / 2])
                : ([-grille[0] / 2, grille[2] - grille[1] / 2, -half.y], [grille[0] / 2, grille[2] + grille[1] / 2, -half.y]))
        }
        if body.kind == .tower {
            for z in [half.y, -half.y] { openings.append(([-half.x + 6, (shell.foot ?? 0) + 7, z], [half.x - 6, shell.height - 62, z])) }
        }
        for flow in body.flows {
            if flow.shape == .ring {
                let base = try #require(shell.baseWidth, "\(body.name) has no base to breathe through")
                #expect((base[0] / 2 - 1...base[1] / 2 + 1).contains(flow.radius ?? 0))
                #expect(flow.path[0][1] < shell.foot ?? 0)
            }
            guard flow.shape == .slot else { continue }
            for end in flow.path.map({ SIMD3($0[0], $0[1], $0[2]) }) {
                // A millimetre or so outside, so it doesn't start within the metal.
                let isAtVent = openings.contains { all(end .> $0.0 - 2.6) && all(end .< $0.1 + 2.6) }
                #expect(isAtVent, "\(flow.role) of fan \(flow.fan ?? 0) at \(end)")
            }
        }
    }

    @Test(arguments: files) func everyFanMovesAir(_ file: URL) throws {
        let body = try MacBodies.load(file)
        let fans = Set(body.parts.compactMap(\.fan))
        #expect(fans == Set(0..<fans.count))
        for role in [MacBody.Flow.Role.intake, .exhaust] {
            #expect(Set(body.flows.filter { $0.role == role }.map { $0.fan ?? 0 }) == fans)
        }
    }

    /// Measured from an X-ray: the slots run from 64 to 85% of the way from hinge to front.
    @Test(arguments: ["macbook-pro-14", "macbook-pro-16", "macbook-pro-14-proled", "macbook-pro-16-proled"])
    func notebooksBreatheInNearTheFront(_ name: String) throws {
        let body = try MacBodies.load(#require(files.first { $0.lastPathComponent == "\(name).json" }))
        let depth = body.shell.depth
        let slots = body.flows.filter { $0.shape == .slot && $0.role == .intake }
        #expect(slots.count == 2)
        for slot in slots {
            let ends = slot.path.map { ($0[2] + depth / 2) / depth }
            #expect(ends.allSatisfy { (0.62...0.87).contains($0) }, "\(name): \(ends)")
            // There has to be an opening where the air goes in.
            let side: MacBody.Port.Side = slot.path[0][0] < 0 ? .left : .right
            let (back, front) = (min(slot.path[0][2], slot.path[1][2]), max(slot.path[0][2], slot.path[1][2]))
            #expect(body.ports.contains { $0.side == side && $0.at - $0.width / 2 <= back && $0.at + $0.width / 2 >= front }, "\(name) has no opening there")
        }
        // And everything warm leaves at the hinge.
        #expect(body.flows.filter { $0.shape == .slot && $0.role == .exhaust }.allSatisfy { flow in flow.path.allSatisfy { $0[2] < -depth / 2 + 2 } })
    }

    /// A script writes some of these files, so running it twice mustn't leave two of anything.
    @Test(arguments: files) func portsDoNotOverlap(_ file: URL) throws {
        // Plates have ports in them, so they only mustn't overlap each other.
        let body = try MacBodies.load(file)
        for all in body.models.map({ body.fitted(to: $0).ports }) {
            checkOverlaps(all.filter { [.panel, .bracket].contains($0.plug) })
            checkOverlaps(all.filter { ![.panel, .bracket].contains($0.plug) })
        }
    }

    private func checkOverlaps(_ ports: [MacBody.Port]) {
        for (index, port) in ports.enumerated() {
            for other in ports.dropFirst(index + 1) where other.side == port.side {
                let isApart = abs(port.at - other.at) >= (port.width + other.width) / 2 || abs(port.y - other.y) >= (port.height + other.height) / 2
                #expect(isApart, "\(port.side) at \(port.at) and \(other.at)")
            }
        }
    }

    /// Notebooks curve up at the sides, and wedges get thin at the front, so parts there can sink into the case or poke through it.
    @Test(arguments: files) func partsSitBetweenFloorAndDeck(_ file: URL) throws {
        let body = try MacBodies.load(file)
        guard body.kind == .laptop else { return }
        let base = NotebookBase(body.shell)
        for part in body.parts {
            var corners: [SIMD2<Float>] = []
            if let path = part.path {
                corners = path.map { SIMD2($0[0], $0[1]) }
            } else {
                let half = SIMD2<Float>(part.size[0], part.size[2]) / 2, middle = SIMD2<Float>(part.at[0], part.at[2])
                for x: Float in [-1, 1] { for z: Float in [-1, 1] { corners.append(middle + half * SIMD2(x, z)) } }
            }
            for corner in corners {
                let top = part.at[1] + part.size[1], room = base.room(at: corner)
                #expect(top > room.lowerBound, "\(part.id) is under the floor at \(corner)")
                #expect(top < room.upperBound, "\(part.id) pokes through the deck at \(corner)")
            }
        }
    }

    @Test func modelsAreListedOnce() throws {
        let models = try files.flatMap { try MacBodies.load($0).models }
        #expect(files.count == 14)
        #expect(Set(models).count == models.count)
    }
}

@Suite struct Keyboards {
    @Test(arguments: [MacBody.FunctionRow.full, .half, .touchBar]) func keysFitWithoutTouching(_ row: MacBody.FunctionRow) {
        let keyboard = Keyboard(functionRow: row)
        let area = CGRect(x: -keyboard.size.width / 2, y: -keyboard.size.height / 2, width: keyboard.size.width, height: keyboard.size.height)
        #expect(keyboard.keys.count > 60)
        for (index, key) in keyboard.keys.enumerated() {
            #expect(area.insetBy(dx: -0.01, dy: -0.01).contains(key.frame), "\(key.legend)")
            for other in keyboard.keys.dropFirst(index + 1) { #expect(!key.frame.intersects(other.frame), "\(key.legend) and \(other.legend)") }
        }
    }
}

@Suite struct Lookup {
    @Test func usesTheModelIdentifierFirst() {
        #expect(MacBodies.body(model: "MacBookPro18,2", marketingName: "")?.name == "MacBook Pro 16-inch")
        #expect(MacBodies.body(model: "MacBookAir10,1", marketingName: "")?.shell.frontHeight != nil)
    }

    @Test(arguments: [
        ("MacBook Pro (14-inch, M9)", "MacBook Pro 14-inch"), ("MacBook Air (15-inch, M9)", "MacBook Air 15-inch"),
        ("MacBook Air (13-inch, M9)", "MacBook Air 13-inch"), ("Mac mini (2030)", "Mac mini, 2024 and later"),
        ("iMac (24-inch, 2030)", "iMac 24-inch"),
    ]) func fallsBackToTheName(_ marketing: String, _ expected: String) {
        #expect(MacBodies.body(model: "Mac99,1", marketingName: marketing)?.name == expected)
    }

    @Test func admitsWhenItDoesNotKnow() {
        #expect(MacBodies.body(model: "Mac99,1", marketingName: "Something new") == nil)
    }
}

@MainActor @Suite struct Air {
    /// Some Macs never sleep, and their window may stay open for weeks.
    @Test func keepsFlowingSmoothly() throws {
        let flow = try #require(MacBodies.all.flatMap(\.flows).first { $0.role == .exhaust })
        func movement(after seconds: Float) throws -> Float {
            let air = try #require(Airflow(flow: flow, seed: 1))
            let looks = UnsafeMutableBufferPointer<SIMD2<Float>>.allocate(capacity: air.strandCount * Airflow.samples * 3)
            defer { looks.deallocate() }
            air.update(level: 0.5, warmth: 0.5, dt: seconds)
            air.light(in: looks, from: 0)
            var least = Float.infinity
            for _ in 0..<30 {
                let before = Array(looks)
                air.update(level: 0.5, warmth: 0.5, dt: 1 / 60)
                air.light(in: looks, from: 0)
                least = min(least, zip(before, looks).map { abs($0.x - $1.x) }.max() ?? 0)
            }
            return least
        }
        let fresh = try movement(after: 1), weeks = try movement(after: 21 * 86_400)
        #expect(fresh > 0.01 && weeks > fresh * 0.7, "it moves by \(weeks) a frame instead of \(fresh)")
    }
}

@MainActor @Suite struct Stages {
    @Test(arguments: MacBodies.all.map(\.name)) func buildsAndCanBeExplored(_ name: String) async throws {
        let body = try #require(MacBodies.all.first { $0.name == name })
        let stage = try await MacStage(body: body, finish: .matching(artwork: nil), chip: "M4", fanCount: body.fanCount)
        let size = CGSize(width: 1000, height: 700)
        #expect(stage.cost.pieces < 80)
        #expect(stage.labels(in: size).isEmpty, "labels belong inside")

        stage.reduceMotion = true
        stage.goInside()
        stage.step(1)
        let labels = stage.labels(in: size)
        #expect(Set(["CPU", "GPU", "Memory"]).isSubset(of: labels.map(\.name)))
        #expect(labels.filter { $0.fan != nil }.count == body.fanCount)
        #expect(stage.partID(for: .cpu) == "cpu")

        stage.focus(on: "gpu")
        #expect(stage.veil == 0)
        stage.step(1)
        #expect(stage.veil == (body.parts.contains { $0.above == true } ? 1 : 0), "what lies over the chip should fade")
        let gpu = try #require(stage.labels(in: size).first { $0.id == "gpu" })
        #expect(abs(gpu.point.x - 500) < 120 && abs(gpu.point.y - 350) < 120, "the camera should centre what you pick")
    }

    /// Checks every corner of every part, because a box that fits on paper can still stick out of a round corner.
    @Test(arguments: MacBodies.all.map(\.name)) func nothingSticksOut(_ name: String) async throws {
        let body = try #require(MacBodies.all.first { $0.name == name }), shell = body.shell
        let builder = MacBuilder(body: body, finish: .matching(artwork: nil), chip: "M4", fanCount: body.fanCount)
        await builder.build()
        let isDisplay = body.kind == .display, top = body.kind == .tower ? shell.height - 55 : shell.height
        let half = isDisplay ? SIMD2(shell.width, shell.panelHeight ?? 0) / 2 : SIMD2(shell.width, shell.depth) / 2
        var farthest: Float = 0, count = 0
        func check(_ entity: Entity) {
            for model in entity.components[ModelComponent.self]?.mesh.contents.models.map({ $0 }) ?? [] {
                for position in model.parts.flatMap({ $0.positions.elements }) {
                    count += 1
                    let place = entity.convert(position: position, to: builder.root) / Meshes.mm
                    let flat = isDisplay ? SIMD2(place.x, place.y - (shell.height - half.y)) : SIMD2(place.x, place.z)
                    // How far outside the rounded outline, and above or below the case.
                    let corner = simd_max(abs(flat) - (half - shell.cornerRadius), .zero)
                    farthest = max(farthest, length(corner) - shell.cornerRadius)
                    farthest = max(farthest, isDisplay ? abs(place.z) - (shell.lid ?? 0) / 2 : max(place.y - top, -place.y))
                }
            }
            for child in entity.children { check(child) }
        }
        check(builder.insides)
        #expect(count > 5000)
        #expect(farthest < 0.1, "\(farthest) mm outside the case")
    }

    @Test func macsThatOpenBelowAreSeenFromBelow() async throws {
        let body = try #require(MacBodies.body(model: "Mac16,10", marketingName: ""))
        let stage = try await MacStage(body: body, finish: .matching(artwork: nil), chip: "M4", fanCount: 1)
        stage.reduceMotion = true
        #expect(stage.rig.position.y > 0)
        for _ in 0..<40 { stage.zoom(by: 0.92); stage.step(0.1) }
        #expect(stage.openness == 1 && stage.rig.position.y < 0)
        for _ in 0..<40 { stage.zoom(by: 1.09); stage.step(0.1) }
        #expect(stage.openness == 0 && stage.rig.position.y > 0, "it should come back up from under the desk")
    }

    @Test func onlyRealFansAreShown() async throws {
        let body = try #require(MacBodies.body(model: "MacBookPro18,2", marketingName: ""))
        let stage = try await MacStage(body: body, finish: .matching(artwork: nil), chip: "M4", fanCount: 1)
        stage.reduceMotion = true
        stage.goInside()
        stage.step(1)
        // The Mac decides how many fans there are, not the file.
        #expect(stage.labels(in: CGSize(width: 1000, height: 700)).filter { $0.fan != nil }.count == 1)
    }

    @Test func drawingStopsWhenNothingMoves() async throws {
        let body = try #require(MacBodies.body(model: "MacBookPro18,2", marketingName: ""))
        let stage = try await MacStage(body: body, finish: .matching(artwork: nil), chip: "M1 Max", fanCount: 2)
        #expect(stage.step(0.03) == .still)
        stage.reading.fans = (0..<2).map { Fan(id: $0, rpm: 1500, minimum: 1500, maximum: 5500) }
        #expect(stage.step(0.03) == .full, "speeding up deserves the full frame rate")
        for _ in 0..<150 { stage.step(0.03) }
        #expect(stage.step(0.03) == .gentle, "everyday speeds need few frames")
        stage.reading.fans = (0..<2).map { Fan(id: $0, rpm: 5500, minimum: 1500, maximum: 5500) }
        for _ in 0..<250 { stage.step(0.03) }
        #expect(stage.step(0.03) == .brisk)
        stage.orbit(dx: 40, dy: 0)
        #expect(stage.step(0.03) == .full)
        stage.reduceMotion = true
        stage.step(0.03)
        #expect(stage.step(0.03) == .still)
    }
}

@MainActor @Suite struct Accuracy {
    /// From Apple's technical specifications: the fans, and the USB-C ports, at the front or sides and at the back.
    nonisolated private static let machines: [(models: [String], fans: Int, near: Int, back: Int)] = [
        (["MacBookAir10,1", "Mac14,2", "Mac14,15", "Mac15,12", "Mac15,13", "Mac16,12", "Mac16,13", "Mac17,3", "Mac17,4", "Mac17,5"], 0, 2, 0),
        (["MacBookPro17,1", "Mac14,7"], 1, 2, 0),
        // The 14-inch with a chip that's neither Pro nor Max has one fan, and the first of them one port fewer.
        (["Mac15,3"], 1, 2, 0),
        (["Mac16,1", "Mac17,2", "Mac18,1"], 1, 3, 0),
        (["MacBookPro18,3", "MacBookPro18,4", "Mac14,5", "Mac14,9", "Mac15,6", "Mac15,8", "Mac15,10", "Mac16,6", "Mac16,8", "Mac17,7", "Mac17,9", "Mac17,11", "Mac17,13"], 2, 3, 0),
        (["MacBookPro18,1", "MacBookPro18,2", "Mac14,6", "Mac14,10", "Mac15,7", "Mac15,9", "Mac15,11", "Mac16,5", "Mac16,7", "Mac17,6", "Mac17,8", "Mac17,10", "Mac17,12"], 2, 3, 0),
        (["iMac21,2", "Mac15,4", "Mac16,2"], 1, 0, 2),
        (["iMac21,1", "Mac15,5", "Mac16,3"], 2, 0, 4),
        (["Macmini9,1", "Mac14,3"], 1, 0, 2),
        (["Mac14,12"], 1, 0, 4),
        (["Mac16,10", "Mac16,11", "Mac17,16", "Mac18,5"], 1, 2, 3),
        (["Mac13,1", "Mac13,2", "Mac14,13", "Mac14,14", "Mac15,14", "Mac16,9", "Mac17,14", "Mac17,15"], 2, 2, 4),
        (["Mac14,8"], 4, 0, 6),
    ]

    @Test func everyModelHasItsOwnPortsAndFans() throws {
        #expect(Set(Self.machines.flatMap(\.models)) == Set(MacBodies.all.flatMap(\.models)), "a model is missing here or in the files")
        for machine in Self.machines {
            for model in machine.models {
                let body = try #require(MacBodies.body(model: model, marketingName: "")).fitted(fans: machine.fans)
                let ports = body.ports.filter { $0.kind == .usbC }
                #expect(ports.filter { $0.side == .back }.count == machine.back, "\(model)")
                #expect(ports.filter { $0.side != .back }.count == machine.near, "\(model)")
                #expect(body.fanCount == machine.fans, "\(model)")
                #expect(Set(body.flows.compactMap(\.fan)).count == machine.fans, "\(model) moves air without a fan")
                // Each flat fan in a big notebook blows through fins of its own.
                if body.shell.cutout != nil { #expect(body.parts.filter { $0.id.hasPrefix("fins-") }.count == machine.fans, "\(model)") }
            }
        }
    }

    /// Up close, a corner drawn in few steps looks like a nut. Every step turns by 2.6 degrees, and SwiftUI's
    /// own shape bends by another 2.5 where its curves meet.
    @Test func cornersAreRoundNotAngular() {
        for radius in [9.8, 13, 31] as [Float] {
            let ring = Meshes.ring(width: 300, depth: 200, radius: radius)
            for index in ring.indices {
                let last = ring[(index + ring.count - 1) % ring.count], next = ring[(index + 1) % ring.count]
                let a = normalize(ring[index] - last), b = normalize(next - ring[index])
                #expect(acos(min(dot(a, b), 1)) * 180 / .pi < 5.5)
            }
        }
    }

    /// The rim of the lid, the glass and the black border keep the same width all the way round.
    @Test func lidsHaveEvenBorders() throws {
        for body in MacBodies.all where body.kind == .laptop {
            let shell = body.shell, r = shell.cornerRadius
            let edge = Meshes.ring(width: shell.width, depth: shell.depth, radius: r)
            for point in Meshes.inset(edge, by: 1.4) {
                let gap = edge.map { distance($0, point) }.min() ?? 0
                #expect(abs(gap - 1.4) < 0.08, "\(body.name)")
            }
            // Along the diagonal the border is a little wider or narrower, but never by much.
            guard shell.cutout != nil, let screen = shell.screen else { continue }
            let border = (shell.width - screen[0]) / 2, corner = shell.screenCorners?[0] ?? r - border
            let root: Float = 1.41421, turned: Float = (r - corner) * (root - 1)
            let across: Float = border * root - turned
            #expect(abs(across - border) < 0.45, "\(body.name)")
        }
    }

    /// The base's corners go straight up at the back, and the open lid hangs behind them.
    @Test func theBackCornersAreSolid() throws {
        for body in MacBodies.all where body.kind == .laptop {
            let base = NotebookBase(body.shell), rings = base.outside()
            let widest = rings[NotebookBase.curveSteps], top = rings[rings.count - 3]
            for (low, high) in zip(widest, top) where abs(low.x) > base.gap / 2 {
                #expect(abs(low.x - high.x) + abs(low.z - high.z) < 0.01, "\(body.name)")
            }
            #expect(rings.allSatisfy { ring in ring.allSatisfy { $0.y > 0 && $0.y <= base.top + 0.001 } }, "\(body.name)")
            // Each ring lies above the last, or the case would fold into itself.
            for (low, high) in zip(rings, rings.dropFirst()) { #expect(zip(low, high).allSatisfy { $0.z > 0 || $1.y > $0.y - 0.01 }, "\(body.name)") }
        }
    }

    @Test func screensFitInsideTheirLids() throws {
        for body in MacBodies.all where body.kind == .laptop {
            let screen = try #require(body.shell.screen, "\(body.name) has no screen size")
            let border = (body.shell.width - screen[0]) / 2
            #expect(border > 3 && border < 12, "\(body.name)")
            #expect(screen[1] + border < body.shell.depth - 6, "\(body.name)")
        }
    }

    @Test(arguments: [("MacBookPro18,2", MacBody.Cutout.notch), ("Mac17,8", .notch), ("Mac18,1", .notch), ("Mac17,10", .island), ("Mac17,13", .island)])
    func onlyThePROLEDModelsHaveAnIsland(model: String, cutout: MacBody.Cutout) {
        #expect(MacBodies.body(model: model, marketingName: "")?.shell.cutout == cutout)
    }

    @Test func aStoppedFanCoastsInsteadOfCutting() async throws {
        let body = try #require(MacBodies.body(model: "MacBookPro18,2", marketingName: ""))
        let stage = try await MacStage(body: body, finish: .matching(artwork: nil), chip: "M1 Max", fanCount: 2)
        func fans(_ rpm: Double) -> [Fan] { (0..<2).map { Fan(id: $0, rpm: rpm, minimum: 1499, maximum: 5348) } }
        stage.reading.fans = fans(5348)
        for _ in 0..<200 { stage.step(1.0 / 30) }
        stage.reading.fans = fans(0)
        var frames = 0
        while stage.step(1.0 / 30) != .still, frames < 300 { frames += 1 }
        // Between one and eight seconds: long enough to see, short enough to be done.
        #expect(frames > 30 && frames < 240)
    }
}
