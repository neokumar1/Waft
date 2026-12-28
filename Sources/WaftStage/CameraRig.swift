import Foundation
import simd

/// An orbiting camera on a spring. It sets off gently, never swings past where it was asked to go,
/// and keeps its speed when it's asked to go somewhere else on the way.
public struct CameraRig {
    static let fieldOfView: Float = 26
    /// Roughly how many seconds the camera takes to get somewhere by itself.
    public static let response = 0.52
    /// How stiff the spring is then, and while the Mac is in someone's hand.
    private static let free = Float(2 * Double.pi / response), held: Float = 22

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
    /// Moves it to the left in the same way, clear of the sidebar.
    var shift: Float = 0
    var shiftGoal: Float = 0
    /// Steps the camera back when there is less room. Doesn't count as zooming.
    var backOff: Float = 1
    var backOffGoal: Float = 1
    /// Of everything that moves, in the order of `packed`.
    private var speed = SIMD16<Float>.zero
    private var stiffness = CameraRig.free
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

    /// The nearest you can be with the case closed, and the farthest with it fully open.
    private var closed: Float { home.distance * 0.80 }
    private var open: Float { inside.distance * 1.04 }

    /// 0 with the case closed, 1 with it fully open. Depends only on how close you are.
    var openness: Float {
        let t = min(max((closed - current.distance) / (closed - open), 0), 1)
        return t * t * (3 - 2 * t)
    }

    public var isInside: Bool { goal.distance < (closed + open) / 2 }

    /// In between, the case is neither solid nor clear. That's for passing through, not for staying.
    /// - Parameter step: The last step of a mouse wheel or a key, to go on in that direction. Going to the nearer
    ///   side would undo every single step, and the case would never open.
    mutating func settle(after step: Float? = nil) {
        guard goal.distance > open, goal.distance < closed else { return }
        let end = step.map { $0 < 1 } ?? isInside ? open : closed
        zoom(by: end / goal.distance)
        goal.distance = end
        stiffness = Self.free
    }

    mutating func orbit(dx: Float, dy: Float) {
        stiffness = Self.held
        goal.yaw -= dx * 0.008
        goal.pitch = min(max(goal.pitch + dy * 0.006, pitches.lowerBound), pitches.upperBound)
    }

    mutating func jump(yaw: Float, pitch: Float, distance: Float) {
        goal = Pose(yaw: yaw, pitch: pitch, distance: distance, target: goal.target)
        current = goal
        speed = .zero
    }

    /// Stands exactly there, with the case as open as asked. Stepping back makes up for the distance that opens it.
    mutating func pose(yaw: Float, pitch: Float, distance: Float, openness: Float, target: SIMD3<Float>) {
        // Turned around, the curve of `openness` is this one.
        let share = 0.5 - sin(asin(1 - 2 * min(max(openness, 0), 1)) / 3)
        goal = Pose(yaw: yaw, pitch: pitch, distance: closed - share * (closed - open), target: target)
        current = goal
        backOffGoal = distance / goal.distance
        backOff = backOffGoal
        speed = .zero
    }

    /// Carries a flick on after the pointer lets go.
    mutating func fling(vx: Float, vy: Float) {
        orbit(dx: vx * 0.18, dy: vy * 0.10)
        stiffness = Self.free
    }

    mutating func zoom(by factor: Float) {
        let wasInside = isInside
        goal.distance = min(max(goal.distance * factor, closest), farthest)
        stiffness = isInside == wasInside ? Self.held : Self.free
        if isInside, !wasInside {
            // Look into the case as it opens, unless already looking from a better angle.
            goal.pitch = inside.pitch < 0 ? min(goal.pitch, inside.pitch * 0.85) : max(goal.pitch, inside.pitch * 0.85)
        } else if !isInside, wasInside {
            goal.target = home.target
            // Come back up from under the desk.
            if inside.pitch < 0 { goal.pitch = max(goal.pitch, home.pitch) }
        }
    }

    mutating func goHome() { glide(to: home) }
    mutating func goInside() { glide(to: inside) }

    mutating func focus(on point: SIMD3<Float>) {
        glide(to: inside)
        goal.target = point
        goal.distance = inside.distance * 0.52
    }

    private mutating func glide(to pose: Pose) {
        goal = pose
        // Not the long way round after several turns.
        goal.yaw += (((current.yaw - pose.yaw) / (2 * .pi)).rounded()) * 2 * .pi
        stiffness = Self.free
    }

    private static func packed(_ pose: Pose, _ lift: Float, _ shift: Float, _ backOff: Float) -> SIMD16<Float> {
        SIMD16(lowHalf: SIMD8(pose.yaw, pose.pitch, pose.distance, pose.target.x, pose.target.y, pose.target.z, lift, shift),
               highHalf: SIMD8(backOff, 0, 0, 0, 0, 0, 0, 0))
    }

    /// Returns true while the camera is still moving.
    mutating func step(_ dt: Float, animated: Bool = true) -> Bool {
        let end = Self.packed(goal, liftGoal, shiftGoal, backOffGoal)
        // The exact position of a critically damped spring, so the frame rate makes no difference.
        let away = Self.packed(current, lift, shift, backOff) - end, pull = speed + away * stiffness
        let fade = exp(-stiffness * dt)
        let now = end + (away + pull * dt) * fade
        speed = (speed - pull * (stiffness * dt)) * fade
        let isMoving = animated && (simd_reduce_add(simd_abs(now - end)) > 0.0003 || simd_reduce_add(simd_abs(speed)) > 0.003)
        guard isMoving else {
            self = arrived
            speed = .zero
            return false
        }
        current = Pose(yaw: now[0], pitch: now[1], distance: now[2], target: [now[3], now[4], now[5]])
        (lift, shift, backOff) = (now[6], now[7], now[8])
        // Thrown hard against the end of its range, it stops there.
        let range = min(goal.pitch, pitches.lowerBound)...max(goal.pitch, pitches.upperBound)
        if !range.contains(current.pitch) { (current.pitch, speed[1]) = (min(max(current.pitch, range.lowerBound), range.upperBound), 0) }
        return true
    }

    /// The point in the middle of the picture.
    var center: SIMD3<Float> {
        let (right, up, _) = axes, height = 2 * current.distance * backOff * tan(Self.fieldOfView * .pi / 360)
        return current.target + (right * shift - up * lift) * height
    }

    var position: SIMD3<Float> { center - axes.forward * current.distance * backOff }

    var axes: (right: SIMD3<Float>, up: SIMD3<Float>, forward: SIMD3<Float>) {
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
