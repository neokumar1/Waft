import CoreGraphics
import simd
import Testing
@testable import WaftStage

@MainActor @Suite struct Framing {
    /// The smallest window, the usual one and a large one. The name takes two short rows when there's little room.
    nonisolated static let rooms: [StageRoom] = [
        (CGSize(width: 820, height: 652), CGRect(x: 24, y: 60, width: 205, height: 80)),
        (CGSize(width: 1080, height: 740), CGRect(x: 24, y: 60, width: 341, height: 62)),
        (CGSize(width: 1728, height: 1050), CGRect(x: 24, y: 60, width: 341, height: 62)),
    ].flatMap { size, header in
        // How much the fan control covers in System, and with the curve of Smart.
        [125, 290].map { StageRoom(size: size, header: header, coveredBottom: $0) }
    }

    @Test(arguments: MacBodies.all.map(\.name)) func everyMacStaysClearOfItsNameAndTheFanControl(_ name: String) async throws {
        let body = try #require(MacBodies.all.first { $0.name == name })
        let stage = try await MacStage(body: body, finish: .matching(artwork: nil), chip: "M4", fanCount: body.fanCount)
        stage.reduceMotion = true
        for room in Self.rooms {
            for isOpen in [false, true] {
                if isOpen { stage.goInside() } else { stage.goHome() }
                stage.fit(room)
                stage.step(1)
                let place = "\(isOpen ? "open" : "closed") in \(Int(room.size.width)) by \(Int(room.size.height)), with \(Int(room.coveredBottom)) covered"
                #expect(!stage.hidesHeader, "runs under its name, \(place)")

                let seen = stage.rig.extent(of: isOpen ? stage.outline.core : stage.outline.core + stage.outline.rest, in: room.size)
                #expect(seen.minX >= 0 && seen.minY >= 0 && seen.maxX <= room.size.width, "leaves the window, \(place): \(seen)")
                // A notebook's wrist rest can lie behind the control. Nothing you can pick is there.
                if body.kind != .laptop || !isOpen {
                    #expect(seen.maxY <= room.size.height - room.coveredBottom + 1, "runs under the fan control, \(place): \(seen)")
                }
                // It also has to be large, or as large as there's room for.
                let space = room.space(besideHeader: false)
                #expect(max(seen.width, seen.height) > 300 || max(seen.width / space.width, seen.height / space.height) > 0.95, "is tiny, \(place): \(seen)")
            }
        }
    }

    /// Beside the sidebar it should look just as it does in a narrower window.
    @Test func theSidebarLeavesTheMacWhole() async throws {
        let body = try #require(MacBodies.body(model: "MacBookPro18,2", marketingName: ""))
        let stage = try await MacStage(body: body, finish: .matching(artwork: nil), chip: "M1 Max", fanCount: 2)
        stage.reduceMotion = true
        for room in Self.rooms {
            for isOpen in [false, true] {
                if isOpen { stage.goInside() } else { stage.goHome() }
                var covered = room
                covered.coveredRight = 290
                stage.fit(covered)
                stage.step(1)
                let seen = stage.rig.extent(of: isOpen ? stage.outline.core : stage.outline.core + stage.outline.rest, in: room.size)
                #expect(seen.minX >= 0 && seen.maxX <= room.size.width - 290, "\(room.size) \(isOpen): \(seen)")
                #expect(!stage.hidesHeader)
                stage.fit(room)
                stage.step(1)
                #expect(stage.rig.shift == 0, "it comes back when the sidebar goes")
            }
        }
    }

    @Test func theNameStepsAsideOnlyWhenTheMacNeedsTheRoom() async throws {
        let body = try #require(MacBodies.body(model: "Mac16,3", marketingName: ""))
        let stage = try await MacStage(body: body, finish: .matching(artwork: nil), chip: "M4", fanCount: body.fanCount)
        #expect(!stage.hidesHeader, "nothing to hide before the window has a size")
        stage.fit(Self.rooms[2])
        #expect(!stage.hidesHeader)
        // Without a frame in between: it should start to fade as soon as you zoom, not when the camera arrives.
        stage.goInside()
        stage.zoom(by: 0.4)
        #expect(stage.hidesHeader)
        stage.goHome()
        #expect(!stage.hidesHeader)
    }

    @Test func overlapsAreFoundForShapesNotJustTheirCorners() throws {
        let rig = CameraRig(home: .init(yaw: 0, pitch: 0, distance: 1, target: .zero), inside: .init(yaw: 0, pitch: 0, distance: 0.5, target: .zero))
        let size = CGSize(width: 400, height: 400)
        let diamond: [SIMD3<Float>] = [[-0.1, 0, 0], [0, 0.1, 0], [0.1, 0, 0], [0, -0.1, 0]]
        #expect(rig.covers(CGRect(x: 190, y: 190, width: 20, height: 20), with: diamond, in: size), "inside it")
        #expect(rig.covers(CGRect(x: 0, y: 0, width: 400, height: 400), with: diamond, in: size), "around it")
        // In the corner of the box around the diamond, but beyond its slanted side.
        #expect(!rig.covers(CGRect(x: 120, y: 120, width: 15, height: 15), with: diamond, in: size))
        #expect(!rig.covers(.zero, with: diamond, in: size))
        #expect(!rig.covers(CGRect(x: 190, y: 190, width: 20, height: 20), with: [], in: size))
    }
}
