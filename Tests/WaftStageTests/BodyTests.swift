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
        // Some were sold with one or two fans, and look different inside.
        for fans in Set(body.parts.compactMap(\.fans) + [body.fanCount]) {
            #expect(body.fitted(fans: fans).parts.filter { $0.kind == .chip }.count == 1, "with \(fans) fans")
        }
        for part in body.parts {
            #expect(part.at.count == 3 && part.size.count == 3, "\(part.id)")
            #expect(part.path?.allSatisfy { $0.count == 2 } ?? true, "\(part.id)")
            #expect(part.size.allSatisfy { $0 > 0 }, "\(part.id)")
            #expect(part.cells?.allSatisfy { $0.count == 4 } ?? true, "\(part.id)")
            #expect(part.arc.map { $0.count == 4 } ?? true, "\(part.id)")
            #expect(part.kind.isFan == (part.fan != nil), "\(part.id)")
        }
        for flow in body.flows {
            #expect(flow.path.count > 1)
            for gate in flow.path {
                let isLine = gate.from?.count == 3 && gate.to?.count == 3, isRound = gate.middle?.count == 3 && gate.radius != nil && gate.arc?.count == 2
                #expect(isLine != isRound, "a gate is either a line or part of a circle")
            }
            // Around a base, air comes from every side. Elsewhere the file has to say from where.
            let opening = try #require(flow.opening)
            #expect((flow.out?.count == 3) != (opening.radius != nil))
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
            let opening = try #require(flow.opening)
            if let radius = opening.radius {
                let base = try #require(shell.baseWidth, "\(body.name) has no base to breathe through")
                #expect((base[0] / 2 - 1...base[1] / 2 + 1).contains(radius))
                #expect(try #require(opening.middle)[1] < shell.foot ?? 0)
                continue
            }
            for end in try [#require(opening.from), #require(opening.to)].map({ SIMD3($0[0], $0[1], $0[2]) }) {
                // A millimetre or so outside, so it doesn't start within the metal.
                let isAtVent = openings.contains { all(end .> $0.0 - 2.6) && all(end .< $0.1 + 2.6) }
                #expect(isAtVent, "\(flow.role) of fan \(flow.fan) at \(end)")
            }
        }
    }

    @Test(arguments: files) func everyFanMovesAir(_ file: URL) throws {
        let body = try MacBodies.load(file)
        let fans = Set(body.parts.compactMap(\.fan))
        #expect(fans == Set(0..<fans.count))
        for role in [MacBody.Flow.Role.intake, .exhaust] {
            #expect(Set(body.flows.filter { $0.role == role }.map(\.fan)) == fans)
        }
    }

    /// Measured from an X-ray: the slots at the sides run from 64 to 85% of the way from hinge to front. Apple's films
    /// show that air also comes in through the middle of the hinge, over the chip.
    @Test(arguments: ["macbook-pro-14", "macbook-pro-16", "macbook-pro-14-proled", "macbook-pro-16-proled"])
    func bigNotebooksBreatheAtTheSidesAndTheHinge(_ name: String) throws {
        let body = try MacBodies.load(#require(files.first { $0.lastPathComponent == "\(name).json" })), depth = body.shell.depth
        func openings(_ role: MacBody.Flow.Role) throws -> [(from: [Float], to: [Float])] {
            try body.flows.filter { $0.role == role }.map { flow in try (#require(flow.opening?.from), #require(flow.opening?.to)) }
        }
        let sides = try openings(.intake).filter { $0.from[0] == $0.to[0] }, hinge = try openings(.intake).filter { $0.from[2] == $0.to[2] }
        #expect(sides.count == 2 && hinge.count >= 2)
        for slot in sides {
            let ends = [slot.from, slot.to].map { ($0[2] + depth / 2) / depth }
            #expect(ends.allSatisfy { (0.62...0.87).contains($0) }, "\(name): \(ends)")
            // There has to be an opening where the air goes in.
            let side: MacBody.Port.Side = slot.from[0] < 0 ? .left : .right
            let (back, front) = (min(slot.from[2], slot.to[2]), max(slot.from[2], slot.to[2]))
            #expect(body.ports.contains { $0.side == side && $0.at - $0.width / 2 <= back && $0.at + $0.width / 2 >= front }, "\(name) has no opening there")
        }
        // Everything warm leaves at the hinge too, but behind the fins, well away from the cool air.
        let coolest = hinge.flatMap { [abs($0.from[0]), abs($0.to[0])] }.max() ?? 0
        for warm in try openings(.exhaust) {
            #expect(max(warm.from[2], warm.to[2]) < -depth / 2 + 2)
            #expect(min(abs(warm.from[0]), abs(warm.to[0])) > coolest + 20)
        }
    }

    /// The two fans of a notebook are each other's mirror image, so they turn opposite ways.
    @Test(arguments: ["macbook-pro-14", "macbook-pro-16", "macbook-pro-14-proled", "macbook-pro-16-proled"])
    func twinFansAreMirrorImages(_ name: String) throws {
        let body = try MacBodies.load(#require(files.first { $0.lastPathComponent == "\(name).json" })).fitted(fans: 2)
        let fans = body.parts.filter(\.kind.isFan).sorted { $0.at[0] < $1.at[0] }
        #expect(fans.count == 2 && fans[0].at[0] == -fans[1].at[0] && fans[0].at[2] == fans[1].at[2] && fans[0].size == fans[1].size)
        #expect(fans[0].offset == fans[1].offset.map { -$0 })
        #expect((fans[0].clockwise ?? true) != (fans[1].clockwise ?? true))
    }

    /// Two openings in the same place are a slip in the file.
    @Test(arguments: files) func portsDoNotOverlap(_ file: URL) throws {
        // Panels have slots in them, and slots have ports, so each only mustn't overlap its own kind.
        let body = try MacBodies.load(file)
        for all in body.models.map({ body.fitted(to: $0).ports }) {
            checkOverlaps(all.filter { $0.plug == .panel })
            checkOverlaps(all.filter { $0.plug == .bracket })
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

/// One design for every Mac: a new body file must not need any rules of its own.
@MainActor @Suite struct Air {
    nonisolated private static let breathing = MacBodies.all.filter { !$0.flows.isEmpty }.map(\.name)

    private typealias Breath = (body: MacBody, room: [Airflow], inside: [Airflow])
    private static var known: [String: Breath] = [:]

    private func air(of name: String) throws -> Breath {
        if let known = Self.known[name] { return known }
        let body = try #require(MacBodies.all.first { $0.name == name }).fitted(fans: 0), all = Airflow.bundles(in: body)
        let breath = (body, all.filter { !$0.isInside }, all.filter(\.isInside))
        Self.known[name] = breath
        return breath
    }

    @Test func onlyMacsWithFansMoveAir() {
        #expect(Self.breathing.count == MacBodies.all.count { $0.fanCount > 0 })
    }

    /// From the room into the fan, or from the fan into the room, without a gap or a jump in the streaks.
    @Test(arguments: breathing) func strandsAreUnbroken(_ name: String) throws {
        let (body, room, inside) = try air(of: name), count = Airflow.samples
        #expect(room.count == body.flows.count && inside.count == room.count)
        for ((flow, room), inside) in zip(zip(body.flows, room), inside) {
            let (first, second) = flow.role == .intake ? (room, inside) : (inside, room)
            #expect(first.fan == flow.fan && second.fan == flow.fan && first.strandCount == second.strandCount)
            // Checked one by one, thousands of points take minutes.
            var faults: [String] = []
            for index in first.strands.indices {
                func check(_ isRight: Bool, _ fault: String) { if !isRight { faults.append("\(flow.role) of fan \(flow.fan), strand \(index): \(fault)") } }
                let (a, b) = (first.points[index * count + count - 1], second.points[index * count])
                check(distance(a.place, b.place) < 0.0001 && a.reach == b.reach, "there's a gap")
                let bends = [(a.along, first.points[index * count + count - 2].along), (b.along, second.points[index * count + 1].along)]
                check(bends.allSatisfy { dot($0.0, $0.1) > 0.75 }, "turns sharply at the opening")
                check(abs(a.solid - b.solid) < 0.05 && abs(a.heat - b.heat) < 0.02 && abs(a.warming - b.warming) < 0.02, "changes colour at the opening")
                let (before, after) = (first.strands[index], second.strands[index])
                check(abs(before.offset + before.length - after.offset) < 0.001 && before.pace == after.pace && before.joins == after.joins, "its streaks jump")
            }
            #expect(faults.isEmpty, "\(faults.prefix(5)) and \(faults.count) in all")
        }
    }

    /// The camera shows every Mac about as large, so strands are as thick and as far apart on all of them.
    @Test(arguments: breathing) func looksTheSameOnEveryMac(_ name: String) throws {
        let (body, room, inside) = try air(of: name), size = body.radius / 230 * Meshes.mm
        #expect((30...400).contains(room.map(\.strandCount).reduce(0, +)))
        for flow in room + inside {
            #expect(flow.strandCount >= 5)
            #expect(flow.strands.enumerated().allSatisfy { index, strand in
                let reach = flow.points[index * Airflow.samples].reach / size
                return strand.glow > 0 ? abs(reach - Airflow.Style.glow) < 0.01 : Airflow.Style.ribbon.contains(reach)
            })
            // Some are there as soon as the fan turns, all of them long before full speed.
            #expect(flow.strands.allSatisfy { (0...0.8).contains($0.joins) })
        }
        for (flow, room) in zip(body.flows, room) {
            let limit = (flow.role == .intake ? Airflow.Style.arriving : Airflow.Style.leaving) * size * 1.35 + (flow.opening?.radius == nil ? 0 : body.shell.width * 0.4 * Meshes.mm)
            let reaches = room.strands.indices.map { distance(room.points[$0 * Airflow.samples].place, room.points[($0 + 1) * Airflow.samples - 1].place) }
            #expect(reaches.allSatisfy { $0 < limit }, "\(reaches.max() ?? 0) is further than \(limit)")
            #expect(room.points.allSatisfy { $0.place.y > 0 }, "air under the desk")
        }
    }

    /// Blue is the room's air and red is hot, on every Mac.
    @Test(arguments: breathing) func colourIsTemperature(_ name: String) throws {
        let (body, room, inside) = try air(of: name)
        for ((flow, room), inside) in zip(zip(body.flows, room), inside) {
            if flow.role == .intake {
                #expect(room.points.allSatisfy { $0.heat < 0.05 && $0.warming == 0 })
            } else {
                // Even on a hot Mac, air that passes nothing warm is far from red.
                let hottest = room.points.map { $0.heat + $0.warming }.max() ?? 0
                #expect(hottest > 0.4 && hottest <= 1 && room.points.allSatisfy { $0.heat < 0.4 })
            }
            #expect(inside.strands.indices.allSatisfy { index in
                let strand = inside.points[index * Airflow.samples..<(index + 1) * Airflow.samples]
                return zip(strand, strand.dropFirst()).allSatisfy { $1.heat + $1.warming > $0.heat + $0.warming - 0.03 }
            }, "it cools down on its way")
        }
        #expect(zip(body.flows, room).contains { $0.role == .exhaust && $1.points.contains { $0.heat + $0.warming > 0.9 } }, "nothing hot leaves")
    }

    @Test(arguments: breathing) func staysWithinTheCase(_ name: String) throws {
        let (body, _, inside) = try air(of: name), shell = body.shell
        // The nearest point of a strand marks its opening, and points are further apart on a large Mac.
        let edge = 3 * max(body.radius / 230, 1)
        let astray = inside.flatMap(\.points).map { $0.place / Meshes.mm }
            .filter { abs($0.x) > shell.width / 2 + edge || abs($0.z) > shell.depth / 2 + edge || !(0...shell.height + edge).contains($0.y) }
        #expect(astray.isEmpty, "\(astray.prefix(4)) and \(astray.count) in all")
    }

    /// Air winds into a fan the way its blades turn.
    @Test(arguments: breathing) func windsTheWayTheFanTurns(_ name: String) throws {
        let (body, _, inside) = try air(of: name), count = Airflow.samples
        for (flow, inside) in zip(body.flows, inside) {
            let fan = try #require(body.parts.first { $0.kind.isFan && $0.fan == flow.fan })
            guard fan.kind != .axial else { continue }
            let axis = body.orientation(of: fan).act([0, 1, 0]), middle = SIMD3(fan.at[0] + (fan.offset ?? 0), fan.at[1], fan.at[2]) * Meshes.mm
            let turning = inside.strands.indices.map { index in
                // Near the end where the fan is.
                let point = inside.points[index * count + (flow.role == .intake ? count - 4 : 3)]
                return dot(cross(point.place - middle, point.along), axis)
            }
            #expect(turning.allSatisfy { fan.clockwise == false ? $0 > 0 : $0 < 0 }, "\(flow.role) of fan \(flow.fan)")
        }
    }

    /// Some Macs never sleep, and their window may stay open for weeks.
    @Test func keepsFlowingSmoothly() throws {
        func movement(after seconds: Float) throws -> Float {
            let air = try #require(air(of: "MacBook Pro 16-inch").room.first)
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
        let sold = try #require(MacBodies.all.first { $0.name == name }), body = sold.fitted(fans: sold.fanCount), shell = body.shell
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
        #expect(stage.step(0.03) == .gentle, "air doesn't need the full frame rate")
        stage.reading.fans = (0..<2).map { Fan(id: $0, rpm: 5500, minimum: 1500, maximum: 5500) }
        for _ in 0..<250 { stage.step(0.03) }
        #expect(stage.step(0.03) == .gentle)
        stage.goInside()
        for _ in 0..<250 { stage.step(0.03) }
        #expect(stage.step(0.03) == .full, "with too few frames, fast blades seem to turn backwards")
        stage.orbit(dx: 40, dy: 0)
        #expect(stage.step(0.03) == .full)
        stage.reduceMotion = true
        stage.step(0.03)
        #expect(stage.step(0.03) == .still)
    }
}

@MainActor @Suite struct Accuracy {
    /// From Apple's technical specifications: the fans, and the USB-C ports, at the front, sides or top and at the back.
    nonisolated private static let machines: [(models: [String], fans: Int, near: Int, back: Int)] = [
        (["MacBookAir10,1", "Mac14,2", "Mac14,15", "Mac15,12", "Mac15,13", "Mac16,12", "Mac16,13", "Mac17,3", "Mac17,4", "Mac17,5"], 0, 2, 0),
        (["MacBookPro17,1", "Mac14,7"], 1, 2, 0),
        // The 14-inch with a chip that's neither Pro nor Max has one fan, and the first of them one port fewer.
        (["Mac15,3"], 1, 2, 0),
        (["Mac16,1", "Mac17,2", "Mac18,1"], 1, 3, 0),
        (["MacBookPro18,3", "MacBookPro18,4", "Mac14,5", "Mac14,9", "Mac15,6", "Mac15,8", "Mac15,10", "Mac16,6", "Mac16,8", "Mac17,7", "Mac17,9", "Mac17,11", "Mac17,13"], 2, 3, 0),
        (["MacBookPro18,1", "MacBookPro18,2", "Mac14,6", "Mac14,10", "Mac15,7", "Mac15,9", "Mac15,11", "Mac16,5", "Mac16,7", "Mac17,6", "Mac17,8", "Mac17,10", "Mac17,12"], 2, 3, 0),
        (["iMac21,2", "Mac15,4", "Mac16,2", "Mac18,3"], 1, 0, 2),
        (["iMac21,1", "Mac15,5", "Mac16,3", "Mac18,4"], 2, 0, 4),
        (["Macmini9,1", "Mac14,3"], 1, 0, 2),
        (["Mac14,12"], 1, 0, 4),
        (["Mac16,10", "Mac16,11", "Mac17,16", "Mac18,5"], 1, 2, 3),
        (["Mac13,1", "Mac13,2", "Mac14,13", "Mac14,14", "Mac15,14", "Mac16,9", "Mac17,14", "Mac17,15"], 2, 2, 4),
        (["Mac14,8"], 4, 2, 6),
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
                #expect(Set(body.flows.map(\.fan)).count == machine.fans, "\(model) moves air without a fan")
                // Each flat fan in a big notebook blows through fins of its own.
                if body.shell.cutout != nil { #expect(body.parts.filter { $0.id.hasPrefix("fins-") }.count == machine.fans, "\(model)") }
            }
        }
    }

    /// Read off Apple's side view of the closed Mac, in millimetres: how thick it is this far in from its front edge.
    @Test(arguments: [(1, 4.8), (2, 5.3), (4, 5.9), (6, 6.8), (10, 7.9), (20, 10.2)] as [(Float, Float)])
    func theWedgeFollowsApplesOutline(inset: Float, thickness: Float) throws {
        let shell = try #require(MacBodies.body(model: "MacBookAir10,1", marketingName: "")).shell
        let front = try #require(shell.frontHeight), lid = try #require(shell.lid), below = try #require(shell.underside), above = try #require(shell.lidEdge)
        func rounding(_ curve: [Float], most: Float = .infinity) -> Float {
            let share = max(1 - inset / curve[0], 0)
            return min(curve[1], most) * (1 - sqrt(1 - share * share))
        }
        let base = front + (shell.height - lid - front) * inset / shell.depth
        #expect(abs(base - rounding(below, most: base * 0.9) + lid - rounding(above) - thickness) < 0.5)
    }

    /// Apple's tour of the Mac mini: the two Thunderbolt ports are the middle two of the M2 Pro's four, and its HDMI port moves aside for the fourth.
    @Test func theMacMinisPortsAreWhereAppleShowsThem() throws {
        func ports(_ model: String, _ plug: MacBody.Port.Plug) throws -> [Float] {
            try #require(MacBodies.body(model: model, marketingName: "")).ports.filter { $0.kind == plug }.map(\.at).sorted()
        }
        #expect(try ports("Mac14,3", .usbC) == Array(ports("Mac14,12", .usbC)[1...2]))
        #expect(try ports("Mac14,3", .hdmi) == [-15.4] && ports("Mac14,12", .hdmi) == [-31])
    }

    /// Apple's tour of the iMac: with two ports, they're where the middle two of four would be. Its repair manual
    /// shows that the fan it keeps is the one on the left, seen from the front.
    @Test func smallerIMacsHaveTheMiddlePortsAndTheLeftFan() throws {
        let body = try #require(MacBodies.body(model: "Mac16,2", marketingName: ""))
        func ports(_ fans: Int) -> [Float] { body.fitted(fans: fans).ports.filter { $0.kind == .usbC }.map(\.at).sorted() }
        #expect(ports(1) == Array(ports(2)[1...2]))
        let fans = body.fitted(fans: 1).parts.filter(\.kind.isFan)
        #expect(fans.count == 1 && fans[0].at[0] < 0)
    }

    /// The back of a Mac Pro is one black panel, and every port there is on it. The top has two more and the power button.
    @Test func theMacProsPortsAreWhereAppleShowsThem() throws {
        let body = try #require(MacBodies.body(model: "Mac14,8", marketingName: ""))
        let panel = try #require(body.ports.first { $0.plug == .panel }), back = body.ports.filter { $0.side == .back && $0.plug != .panel }
        for port in back {
            #expect(abs(port.at - panel.at) + port.width / 2 < panel.width / 2 && abs(port.y - panel.y) + port.height / 2 < panel.height / 2)
        }
        func count(_ plug: MacBody.Port.Plug, _ side: MacBody.Port.Side) -> Int { body.ports.filter { $0.kind == plug && $0.side == side }.count }
        #expect(count(.usbC, .back) == 6 && count(.usbA, .back) == 2 && count(.hdmi, .back) == 2 && count(.ethernet, .back) == 2)
        #expect(count(.audio, .back) == 1 && count(.mains, .back) == 1 && count(.bracket, .back) == 8)
        #expect(count(.usbC, .top) == 2 && count(.button, .top) == 1 && count(.light, .top) == 1)
        // They're at the front end, where the fans are.
        #expect(body.ports.filter { $0.side == .top }.allSatisfy { $0.y > 100 })
        // Nothing blows through the panel.
        for flow in body.flows where flow.role == .exhaust {
            let end = try #require(flow.path.last), from = try #require(end.from), to = try #require(end.to), height = end.height ?? 0
            let isBeside = min(abs(from[0]), abs(to[0])) >= panel.width / 2 && from[0] * to[0] > 0
            #expect(isBeside || min(from[1], to[1]) - height / 2 > panel.y + panel.height / 2, "fan \(flow.fan)")
        }
    }

    /// Batteries, from repair guides: a notebook isn't a smaller copy of another one.
    @Test(arguments: [("Mac17,5", 2), ("MacBookAir10,1", 3), ("Mac14,2", 4), ("Mac14,15", 6)])
    func notebooksWithoutFansHaveTheirOwnInsides(model: String, cells: Int) throws {
        let parts = try #require(MacBodies.body(model: model, marketingName: "")).parts
        #expect(parts.filter { $0.kind == .battery }.count == cells)
        // The plate over the chip takes its heat, and shows it.
        let chip = try #require(parts.first { $0.kind == .chip }), plate = try #require(parts.first { $0.kind == .spreader && $0.group == .cpu })
        #expect(plate.tone == .black && abs(plate.at[0] - chip.at[0]) < plate.size[0] / 2 && abs(plate.at[2] - chip.at[2]) < plate.size[2] / 2)
        #expect(!parts.contains { $0.kind == .pipe || $0.kind.isFan })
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

    /// Measured in Apple's side views, in millimetres from the back edge. The long air slots have a bridge in the middle.
    @Test(arguments: [("macbook-pro-14-proled", [27.2, 45.7, 60.6, 73.5], [27.1, 45.5, 70.2], [90, 138.4, 140.9, 189.4], 9.1),
                      ("macbook-pro-16-proled", [32.8, 51.4, 66.2, 79.2], [33, 51.5, 76.1], [94.2, 154.6, 157.2, 217.7], 10.1)] as [(String, [Float], [Float], [Float], Float)])
    func thePROLEDModelsSidesAreAsAppleShowsThem(name: String, left: [Float], right: [Float], slots: [Float], height: Float) throws {
        let body = try MacBodies.load(#require(files.first { $0.lastPathComponent == "\(name).json" })), back = body.shell.depth / 2
        func near(_ found: [Float], _ expected: [Float], _ limit: Float) -> Bool {
            found.count == expected.count && zip(found, expected).allSatisfy { abs($0 - $1) < limit }
        }
        for (side, expected) in [(MacBody.Port.Side.left, left), (.right, right)] {
            let all = body.ports.filter { $0.side == side }.sorted { $0.at < $1.at }
            let ports = all.filter { $0.width < 40 }, long = all.filter { $0.width > 40 }
            let places: [Float] = ports.map { $0.at + back }
            var ends: [Float] = []
            for slot in long {
                let middle: Float = slot.at + back, half: Float = slot.width / 2
                ends += [middle - half, middle + half]
            }
            #expect(near(places, expected, 0.6), "\(name) \(side): \(places)")
            #expect(near(ends, slots, 0.6), "\(name) \(side): \(ends)")
            let slotHeight: Float = NotebookBase.feet + 3
            for slot in long { #expect(abs(slot.y - slotHeight) < 0.3, "\(name) \(side)") }
            // The HDMI port has a test of its own.
            for port in ports where port.height < 4 { #expect(abs(port.y - height) < 0.3, "\(name) \(side)") }
        }
    }

    /// In all of Apple's side views the HDMI port hangs half a millimetre lower than the USB-C port next to it.
    @Test(arguments: ["macbook-pro-14", "macbook-pro-16", "macbook-pro-14-proled", "macbook-pro-16-proled"])
    func theHDMIPortHangsLower(_ name: String) throws {
        let ports = try MacBodies.load(#require(files.first { $0.lastPathComponent == "\(name).json" })).ports.filter { $0.side == .right && $0.width < 40 }.sorted { $0.at < $1.at }
        #expect(ports.count == 3 && ports[0].height > 4)
        #expect((0.3...0.7).contains(ports[1].y - ports[0].y), "\(name)")
    }

    /// Measured in teardown photos: how far the SSD is from the chip, to the right and towards the front (on the iMac: up), and how wide the board is.
    @Test(arguments: [("macbook-air-13", 36, -12, 187), ("macbook-air-15", 38.6, -7, 187), ("macbook-air-m1", -74, -10, 172), ("macbook-neo", 66, 2.7, 191),
                      ("mac-mini-2020", -23.3, 26.2, 136), ("imac-24", -31, 13, 239)] as [(String, Float, Float, Float)])
    func theSSDIsWhereTeardownsShowIt(name: String, right: Float, front: Float, width: Float) throws {
        let body = try MacBodies.load(#require(files.first { $0.lastPathComponent == "\(name).json" })), up = body.kind == .display ? 1 : 2
        let chip = try #require(body.parts.first { $0.kind == .chip }), storage = try #require(body.parts.first { $0.kind == .storage })
        let across: Float = storage.at[0] - chip.at[0], along: Float = storage.at[up] - chip.at[up]
        #expect(abs(across - right) < 2, "\(name): \(across)")
        #expect(abs(along - front) < 2, "\(name): \(along)")
        // It's soldered to the board.
        let board = try #require(body.parts.first { $0.id == "board" })
        #expect(abs(board.size[0] - width) < 3, "\(name)")
        let reach: Float = abs(storage.at[0] - board.at[0]) + storage.size[0] / 2
        if board.path == nil { #expect(reach < board.size[0] / 2, "\(name)") }
    }

    /// As in the 2019 Mac Pro, where people stopped one fan after the other: the blower, then the ones at the front from the bottom up.
    @Test func theMacProCountsItsFansFromTheBlowerUp() throws {
        let body = try #require(MacBodies.body(model: "Mac14,8", marketingName: "")), fans = body.parts.filter(\.kind.isFan).sorted { ($0.fan ?? 0) < ($1.fan ?? 0) }
        #expect(fans.map(\.id) == ["blower", "fan-bottom", "fan-middle", "fan-top"])
        #expect(fans.dropFirst().map { $0.at[1] } == fans.dropFirst().map { $0.at[1] }.sorted())
        // Each fan's air passes at the height of that fan.
        for flow in body.flows {
            let opening = try #require(flow.opening), fan = try #require(fans.first { $0.fan == flow.fan })
            let low: Float = try #require(opening.from)[1], high: Float = try #require(opening.to)[1], middle: Float = (low + high) / 2
            #expect(abs(middle - fan.at[1]) < 30, "\(fan.id), \(flow.role)")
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
