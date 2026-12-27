import Foundation
import simd

/// An orbiting camera that eases towards where it was asked to go.
public struct CameraRig {
    static let fieldOfView: Float = 26

    struct Pose: Equatable {
        var yaw: Float
        var pitch: Float
        var distance: Float
        var target: SIMD3<Float>
    }

    var current: Pose
    var goal: Pose
    /// Moves the picture up by this share of the view's height, clear of controls below it.
    var lift: Float = 0
    var liftGoal: Float = 0
    /// Steps the camera back when there is less room. Doesn't count as zooming.
    var backOff: Float = 1
    var backOffGoal: Float = 1
    let home: Pose
    let inside: Pose
    let closest: Float
    let farthest: Float
    /// How far down and up you can look from. Below zero is under the desk.
    let pitches: ClosedRange<Float>

    init(home: Pose, inside: Pose, lowest: Float = 0.06) {
        self.home = home
        self.inside = inside
        pitches = lowest...1.45
        current = home
        goal = home
        closest = inside.distance * 0.32
        farthest = home.distance * 1.5
    }

    /// 0 with the case closed, 1 with it fully open. Depends only on how close you are.
    var openness: Float {
        let start = home.distance * 0.80, end = inside.distance * 1.04
        let t = min(max((start - current.distance) / (start - end), 0), 1)
        return t * t * (3 - 2 * t)
    }

    public var isInside: Bool { goal.distance < (home.distance * 0.80 + inside.distance * 1.04) / 2 }

    mutating func orbit(dx: Float, dy: Float) {
        goal.yaw -= dx * 0.008
        goal.pitch = min(max(goal.pitch + dy * 0.006, pitches.lowerBound), pitches.upperBound)
    }

    mutating func jump(yaw: Float, pitch: Float, distance: Float) {
        goal = Pose(yaw: yaw, pitch: pitch, distance: distance, target: goal.target)
        current = goal
    }

    /// Carries a flick on after the pointer lets go.
    mutating func fling(vx: Float, vy: Float) { orbit(dx: vx * 0.18, dy: vy * 0.10) }

    mutating func zoom(by factor: Float) {
        let wasInside = isInside
        goal.distance = min(max(goal.distance * factor, closest), farthest)
        if isInside, !wasInside {
            // Look into the case as it opens, unless already looking from a better angle.
            goal.pitch = inside.pitch < 0 ? min(goal.pitch, inside.pitch * 0.85) : max(goal.pitch, inside.pitch * 0.85)
        } else if !isInside, wasInside {
            goal.target = home.target
            // Come back up from under the desk.
            if inside.pitch < 0 { goal.pitch = max(goal.pitch, home.pitch) }
        }
    }

    mutating func goHome() { goal = nearest(home) }
    mutating func goInside() { goal = nearest(inside) }

    mutating func focus(on point: SIMD3<Float>) {
        goal = nearest(inside)
        goal.target = point
        goal.distance = inside.distance * 0.52
    }

    /// Avoids spinning the long way round after several turns.
    private func nearest(_ pose: Pose) -> Pose {
        var pose = pose
        pose.yaw += (((current.yaw - pose.yaw) / (2 * .pi)).rounded()) * 2 * .pi
        return pose
    }

    /// Returns true while the camera is still moving.
    mutating func step(_ dt: Float, animated: Bool = true) -> Bool {
        let blend = animated ? 1 - exp(-dt * 8) : 1
        current.yaw += (goal.yaw - current.yaw) * blend
        current.pitch += (goal.pitch - current.pitch) * blend
        current.distance += (goal.distance - current.distance) * blend
        current.target += (goal.target - current.target) * blend
        lift += (liftGoal - lift) * blend
        backOff += (backOffGoal - backOff) * blend
        let rest = abs(liftGoal - lift) + abs(backOffGoal - backOff) + abs(goal.yaw - current.yaw) + abs(goal.pitch - current.pitch)
            + abs(goal.distance - current.distance) * 4 + distance(goal.target, current.target) * 4
        if rest < 0.0005 { current = goal; lift = liftGoal; backOff = backOffGoal; return false }
        return true
    }

    /// The point in the middle of the picture.
    var center: SIMD3<Float> {
        current.target - axes.up * lift * 2 * current.distance * backOff * tan(Self.fieldOfView * .pi / 360)
    }

    var position: SIMD3<Float> { center - axes.forward * current.distance * backOff }

    private var axes: (right: SIMD3<Float>, up: SIMD3<Float>, forward: SIMD3<Float>) {
        let forward = -SIMD3(
            sin(current.yaw) * cos(current.pitch), sin(current.pitch), cos(current.yaw) * cos(current.pitch))
        let right = normalize(cross(forward, [0, 1, 0]))
        return (right, cross(right, forward), forward)
    }

    /// Where a point appears, in a view of the given size with its origin at the top left.
    func project(_ point: SIMD3<Float>, in size: SIMD2<Float>) -> SIMD2<Float>? {
        let (right, up, forward) = axes
        let offset = point - position
        let depth = dot(offset, forward)
        guard depth > 0.01 else { return nil }
        let scale = size.y / 2 / tan(Self.fieldOfView * .pi / 360) / depth
        return SIMD2(size.x / 2 + dot(offset, right) * scale, size.y / 2 - dot(offset, up) * scale)
    }

    func ray(through point: SIMD2<Float>, in size: SIMD2<Float>) -> (origin: SIMD3<Float>, direction: SIMD3<Float>) {
        let (right, up, forward) = axes
        let scale = tan(Self.fieldOfView * .pi / 360) / (size.y / 2)
        let direction = forward + right * (point.x - size.x / 2) * scale - up * (point.y - size.y / 2) * scale
        return (position, normalize(direction))
    }
}
