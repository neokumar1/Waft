import CoreGraphics
import simd

/// The Mac's outer shape, to work out which part of the view it takes up.
struct Outline {
    /// What you still see when you look inside.
    var core: [SIMD3<Float>] = []
    /// A notebook's lid or an iMac's foot.
    var rest: [SIMD3<Float>] = []
}

/// The part of the window the Mac can use.
public struct StageRoom: Equatable, Sendable {
    public var size: CGSize
    /// Where the Mac's name and details are written.
    public var header: CGRect
    /// How much the fan control covers, with the gap below it.
    public var coveredBottom: CGFloat
    /// How much the sidebar covers.
    public var coveredRight: CGFloat

    public init(size: CGSize, header: CGRect, coveredBottom: CGFloat, coveredRight: CGFloat = 0) {
        self.size = size
        self.header = header
        self.coveredBottom = coveredBottom
        self.coveredRight = coveredRight
    }

    /// The same without the part under the sidebar.
    var besideSidebar: StageRoom {
        StageRoom(size: CGSize(width: size.width - coveredRight, height: size.height), header: header, coveredBottom: coveredBottom)
    }

    /// The free space above the fan control, with a little air around it: next to the name or only below it.
    func space(besideHeader: Bool) -> CGRect {
        let gap: CGFloat = 14, top = besideHeader ? header.minY : header.maxY + gap
        return CGRect(x: 28, y: top, width: max(size.width - 56, 100), height: max(size.height - top - coveredBottom - gap, 100))
    }
}

extension CameraRig {
    /// The camera once it has arrived where it's going.
    var arrived: CameraRig {
        var rig = self
        (rig.current, rig.lift, rig.shift, rig.backOff) = (goal, liftGoal, shiftGoal, backOffGoal)
        return rig
    }

    /// How far to step back and lift the picture for some points to fill a part of the view.
    func framing(_ points: [SIMD3<Float>], from pose: Pose, within space: CGRect, of size: CGSize) -> (lift: Float, backOff: Float) {
        var trial = self
        (trial.current, trial.lift, trial.shift, trial.backOff) = (pose, 0, 0, 1)
        let view = SIMD2(Float(size.width), Float(size.height))
        // Nearer parts grow faster than others, so this takes a few rounds to settle.
        for _ in 0..<10 {
            let seen = points.compactMap { trial.project($0, in: view) }
            guard let first = seen.first else { break }
            let low = seen.reduce(first, simd_min), high = seen.reduce(first, simd_max)
            // The Mac stays in the middle of the window, so the side that reaches further counts.
            let reach = max(view.x / 2 - low.x, high.x - view.x / 2) * 2
            trial.backOff *= max(reach / Float(space.width), (high.y - low.y) / Float(space.height))
            trial.lift += ((low.y + high.y) / 2 - Float(space.midY)) / view.y
        }
        return (trial.lift, trial.backOff)
    }

    /// The box around some points, as they appear in the view.
    func extent(of points: [SIMD3<Float>], in size: CGSize) -> CGRect {
        let seen = points.compactMap { project($0, in: SIMD2(Float(size.width), Float(size.height))) }
        guard let first = seen.first else { return .null }
        let low = seen.reduce(first, simd_min), high = seen.reduce(first, simd_max)
        return CGRect(x: CGFloat(low.x), y: CGFloat(low.y), width: CGFloat(high.x - low.x), height: CGFloat(high.y - low.y))
    }

    /// Whether the shape around some points lies behind a part of the view.
    func covers(_ space: CGRect, with points: [SIMD3<Float>], in size: CGSize) -> Bool {
        let hull = Self.hull(points.compactMap { project($0, in: SIMD2(Float(size.width), Float(size.height))) })
        guard hull.count > 2, !space.isEmpty else { return false }
        let corners = [(space.minX, space.minY), (space.maxX, space.minY), (space.maxX, space.maxY), (space.minX, space.maxY)].map { SIMD2(Float($0.0), Float($0.1)) }
        // Two convex shapes are apart when all of one lies beyond an edge of the other.
        func isApart(_ a: [SIMD2<Float>], _ b: [SIMD2<Float>]) -> Bool {
            a.indices.contains { index in
                let start = a[index], edge = a[(index + 1) % a.count] - start
                return b.allSatisfy { Self.turn(edge, $0 - start) <= 0 }
            }
        }
        return !isApart(hull, corners) && !isApart(corners, hull)
    }

    private static func turn(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float { a.x * b.y - a.y * b.x }

    /// The rubber band around some points, always turning the same way.
    private static func hull(_ points: [SIMD2<Float>]) -> [SIMD2<Float>] {
        func half(_ points: [SIMD2<Float>]) -> [SIMD2<Float>] {
            var chain: [SIMD2<Float>] = []
            for point in points {
                while chain.count > 1, turn(chain[chain.count - 1] - chain[chain.count - 2], point - chain[chain.count - 1]) <= 0 { chain.removeLast() }
                chain.append(point)
            }
            return Array(chain.dropLast())
        }
        let sorted = points.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
        return half(sorted) + half(sorted.reversed())
    }
}
