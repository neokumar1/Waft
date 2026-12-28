import simd
import Testing
@testable import WaftStage

struct CameraTests {
    private let home = CameraRig.Pose(yaw: 0.5, pitch: 0.3, distance: 2, target: .zero)
    private let inside = CameraRig.Pose(yaw: 0.2, pitch: 0.9, distance: 1, target: [0.05, 0, 0.02])
    private var rig: CameraRig { CameraRig(home: home, inside: inside) }

    private func frames(_ count: Int, of rig: inout CameraRig, every dt: Float = 1.0 / 60) -> [CameraRig.Pose] {
        (0..<count).map { _ in _ = rig.step(dt); return rig.current }
    }

    @Test func arrivesWithoutSwingingPast() {
        var rig = rig
        rig.goInside()
        let way = frames(90, of: &rig).map(\.distance)
        #expect(zip(way, way.dropFirst()).allSatisfy { $0 >= $1 } && way.last == 1)
        #expect(way[0] > 1.98, "it sets off gently")
        #expect(way[29] < 1.1, "and is nearly there after half a second")
        let isMoving = rig.step(1.0 / 60)
        #expect(!isMoving, "nothing left to draw")
    }

    /// Halfway in, the case would be neither solid nor clear, and hide the air.
    @Test func zoomingEndsWithTheCaseOpenOrClosed() {
        for step in 0...60 {
            var rig = rig
            rig.zoom(by: 1 - Float(step) / 100)
            let wasInside = rig.isInside, wanted = rig.goal.distance
            rig.settle()
            #expect(rig.isInside == wasInside, "it goes to the nearer side")
            _ = frames(120, of: &rig)
            #expect(rig.openness == (wasInside ? 1 : 0), "after zooming to \(wanted)")
            // Where the case was already open or closed, nothing moves by itself.
            if wanted >= 1.6 || wanted <= 1.04 { #expect(rig.current.distance == wanted) }
        }
    }

    /// One click at a time, with a rest after each.
    @Test(arguments: [Float(0.99), 0.94, 0.85]) func aMouseWheelOpensAndClosesTheCase(step: Float) {
        var rig = rig
        func turn(_ step: Float, until isDone: (CameraRig) -> Bool) -> Int {
            for click in 1...60 {
                rig.zoom(by: step)
                rig.settle(after: step)
                _ = frames(120, of: &rig)
                #expect(rig.openness == 0 || rig.openness == 1)
                if isDone(rig) { return click }
            }
            return .max
        }
        #expect(turn(step) { $0.isInside } < 30)
        #expect(rig.current.pitch >= inside.pitch * 0.85, "it looks into the case")
        #expect(turn(1 / step) { !$0.isInside } < 30)
        #expect(rig.goal.target == home.target)
    }

    /// Changing your mind halfway has to bend the way there, not break it.
    @Test func keepsItsSpeedWhenInterrupted() {
        for wait in [6, 12, 20] {
            var rig = rig
            var way = [rig.current.distance]
            rig.goInside()
            way += frames(wait, of: &rig).map(\.distance)
            rig.goHome()
            way += frames(90, of: &rig).map(\.distance)
            let speeds = zip(way, way.dropFirst()).map { $1 - $0 }
            let sharpest = zip(speeds, speeds.dropFirst()).map { abs($1 - $0) }.max() ?? 1
            // As hard as the spring pulls over the whole way, which is one long here, and no harder.
            let pull = Float(pow(2 * .pi / CameraRig.response / 60, 2))
            #expect(sharpest <= pull, "after \(wait) frames: \(sharpest)")
            #expect(way.last == 2)
        }
    }

    @Test func looksTheSameAtAnyFrameRate() {
        var often = rig, seldom = rig
        often.goInside()
        seldom.goInside()
        let a = frames(24, of: &often), b = frames(6, of: &seldom, every: 4.0 / 60)
        #expect(abs(a[23].distance - b[5].distance) < 0.0001 && abs(a[23].yaw - b[5].yaw) < 0.0001)
    }

    @Test func aHardThrowStopsAtTheEnd() {
        var rig = rig
        for _ in 0..<10 { rig.orbit(dx: 0, dy: 90); _ = rig.step(1.0 / 60) }
        rig.fling(vx: 0, vy: 9000)
        #expect(frames(120, of: &rig).allSatisfy { $0.pitch <= 1.4501 })
    }

    @Test func takesTheShortWayHome() {
        var rig = rig
        rig.orbit(dx: -2000, dy: 0)
        _ = frames(200, of: &rig)
        let start = rig.current.yaw
        rig.goHome()
        #expect(abs(rig.goal.yaw - start) <= .pi + 0.001)
    }

    @Test func reduceMotionGoesThereAtOnce() {
        var rig = rig
        rig.goInside()
        let isMoving = rig.step(1.0 / 60, animated: false)
        #expect(!isMoving && rig.current == rig.goal)
    }

    /// In a film the case can be open from afar and closed from up close.
    @Test func filmsOpenTheCaseFromAnywhere() {
        for distance: Float in [0.4, 1, 3] {
            for openness: Float in [0, 0.1, 0.5, 0.9, 1] {
                var rig = rig
                rig.pose(yaw: 1, pitch: 0.4, distance: distance, openness: openness, target: [0.1, 0, 0])
                #expect(abs(rig.openness - openness) < 0.001)
                #expect(abs(simd_distance(rig.position, [0.1, 0, 0]) - distance) < 0.001)
                let isMoving = rig.step(1.0 / 60)
                #expect(!isMoving, "it stays where it was put")
            }
        }
    }
}
