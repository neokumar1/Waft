import Foundation
import WaftCore

/// Remembers, across a crash, that Waft had taken the fans.
public protocol ControlMarker: AnyObject {
    var isSet: Bool { get set }
}

/// The rules for taking fans from macOS and giving them back.
///
/// Every path that isn't a fresh, valid request from the app ends in `release()`.
/// Not thread safe: the helper keeps it on one queue.
///
/// `now` is in seconds, from a clock that nobody can set. With the time of day, changing the
/// Mac's clock would stretch or skip the limits below.
public final class FanController {
    /// At this temperature the fans go to maximum, whatever was asked for.
    public static let ceiling = 95.0
    /// They stay there until the chip has cooled to this.
    public static let recovered = 85.0
    static let unlockTimeout: TimeInterval = 10
    static let unlockRetry: TimeInterval = 0.1
    static let conflictPause: TimeInterval = 10
    static let conflictWindow: TimeInterval = 60
    static let conflictLimit = 3
    static let releaseLimit = 30
    // Fan firmware accepts a write at once but keeps reporting the old value for a
    // while. On an M1 Max that took up to 280 ms.
    static let poll: TimeInterval = 0.05
    static let settleTime: TimeInterval = 0.5
    static let confirmTimeout: TimeInterval = 1.5
    static let releaseTimeout: TimeInterval = 1.5
    /// How long after a write to wait before a different value means another app.
    static let conflictGrace: TimeInterval = 0.9
    /// Differences in rpm up to this are rounding.
    static let tolerance = 25.0

    private struct Control {
        var keys: FanKeys
        var mode: FourCC
        var range: ClosedRange<Double>
        var requested: Double
        /// The last target sent to the SMC.
        var written: Double?
    }

    private let smc: SMCPort
    private let marker: ControlMarker
    private let hottest: () -> Double?
    private let pause: (TimeInterval) -> Void

    private var controls: [Control] = []
    private var lastContact = -TimeInterval.infinity
    private var lastTemperature = -TimeInterval.infinity
    /// Every key set to 1 on the way to manual control. All of them have to go back to 0.
    private var touched: [FourCC] = []
    private var settled = -TimeInterval.infinity
    private var isProtecting = false
    private var isAsleep = false
    private var conflicts: [TimeInterval] = []
    private var conflictUntil = -TimeInterval.infinity

    public private(set) var state: FanControlState = .system
    public var isControlling: Bool { !controls.isEmpty }
    /// True when the hardware hasn't confirmed that macOS has the fans back. `tick` keeps trying.
    public private(set) var isReleasePending = false
    /// Time spent waiting for macOS to let go, which doesn't count as lost contact.
    private var waited: TimeInterval = 0
    private var releaseAttempts = 0

    /// - Parameters:
    ///   - hottest: The hottest CPU or GPU reading, or nil if none can be read.
    ///   - pause: Waits between attempts while macOS lets go of the fans.
    public init(
        smc: SMCPort, marker: ControlMarker,
        hottest: @escaping () -> Double?,
        pause: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }
    ) {
        self.smc = smc
        self.marker = marker
        self.hottest = hottest
        self.pause = pause
    }

    /// If a previous helper died while holding the fans, give them back.
    public func recover() {
        guard marker.isSet else { return }
        let count = Int(smc.number("FNum") ?? 0).clamped(to: 0...9)
        touched = (0..<count).compactMap { modeKey(FanKeys(index: $0)) } + ["Ftst"].filter { smc.number($0) != nil }
        release()
    }

    @discardableResult
    public func setSpeeds(_ speeds: [Double], now: TimeInterval) -> FanControlState {
        guard !isAsleep else { return .asleep }
        guard now >= conflictUntil else { return .otherApp }
        if isReleasePending { release() }
        guard !speeds.isEmpty, speeds.allSatisfy(\.isFinite) else {
            releaseIfControlling()
            return .refused
        }
        let temperature = hottest()
        if temperature != nil { lastTemperature = now }
        // Without a temperature there is no way to protect the Mac, so don't start. Once started,
        // a missed reading is no reason to stop, but several seconds of them are.
        guard temperature != nil || isControlling && now - lastTemperature <= HelperInfo.contactTimeout else {
            releaseIfControlling()
            return .refused
        }
        lastContact = now
        waited = 0

        if !isControlling {
            switch acquire(speeds, now: now) {
            case .waft:
                lastContact = now + waited
                lastTemperature = lastContact
            case let failure:
                state = failure == .otherApp ? .otherApp : .system
                return failure
            }
        }
        guard speeds.count == controls.count else {
            release()
            return .refused
        }
        for index in controls.indices {
            controls[index].requested = speeds[index].clamped(to: controls[index].range)
        }
        if let temperature { updateProtection(temperature) }
        return applyTargets(now: now)
    }

    /// Call about once a second while controlling.
    public func tick(now: TimeInterval) {
        waited = 0
        if isReleasePending { release() }
        guard isControlling else { return }
        if now - lastContact > HelperInfo.contactTimeout {
            release()
            return
        }
        if let temperature = hottest() {
            lastTemperature = now
            updateProtection(temperature)
        } else if now - lastTemperature > HelperInfo.contactTimeout {
            release()
            return
        }
        if now >= settled, somethingElseChangedTheFans() {
            conflicts = conflicts.filter { now - $0 < Self.conflictWindow } + [now]
            if conflicts.count >= Self.conflictLimit {
                conflicts = []
                conflictUntil = now + Self.conflictPause
                giveWay()
                return
            }
            for control in controls { try? smc.write(control.mode, number: 1) }
        }
        applyTargets(now: now)
    }

    /// Gives every fan Waft has touched back to macOS, and waits for the hardware to agree.
    public func release() {
        // Always write, whatever the mode reads: the hardware reports changes late, so a
        // fan can look automatic just before an earlier request for manual lands.
        for key in touched { try? smc.write(key, number: 0) }
        var elapsed = 0.0, calm = 0.0, sinceWrite = 0.0
        while !touched.isEmpty, elapsed < Self.releaseTimeout, calm < Self.settleTime {
            wait(Self.poll)
            elapsed += Self.poll
            sinceWrite += Self.poll
            let held = touched.filter { smc.number($0) == 1 }
            calm = held.isEmpty ? calm + Self.poll : 0
            if !held.isEmpty, sinceWrite >= Self.settleTime {
                for key in held { try? smc.write(key, number: 0) }
                sinceWrite = 0
            }
        }
        let isStuck = touched.contains { smc.number($0) == 1 }
        releaseAttempts = isStuck ? releaseAttempts + 1 : 0
        // After this long, whatever holds the fans is more likely another app than a missed write.
        isReleasePending = isStuck && releaseAttempts < Self.releaseLimit
        let unfinished = touched
        forget()
        if isReleasePending {
            // Remember, even if this process dies, that the fans still have to go back.
            marker.isSet = true
            touched = unfinished
        }
    }

    /// Steps aside for an app that keeps changing the fans.
    ///
    /// Everything goes back to macOS once, including fans the other app never touched. They would
    /// otherwise stay at Waft's speed with nobody watching the temperature. If the other app takes
    /// a fan again, that one is its own.
    private func giveWay() {
        let ours = Dictionary(uniqueKeysWithValues: controls.map { control in
            (control.mode, (target: control.keys.target, speed: isProtecting ? control.range.upperBound : control.requested))
        })
        release()
        if isReleasePending {
            let taken = touched.filter { mode in
                guard let own = ours[mode], smc.number(mode) == 1, let target = smc.number(own.target) else { return false }
                return abs(target - own.speed) > Self.tolerance
            }
            // Whoever holds a fan may need the unlock for it too.
            touched.removeAll { taken.contains($0) || ($0 == "Ftst" && !taken.isEmpty) }
            if !touched.contains(where: { smc.number($0) == 1 }) {
                (isReleasePending, releaseAttempts) = (false, 0)
                forget()
            }
        }
        state = .otherApp
    }

    /// Fans that Waft isn't holding may belong to another app, so leave those alone.
    private func releaseIfControlling() {
        if isControlling { release() }
    }

    public func systemWillSleep() {
        isAsleep = true
        releaseIfControlling()
        state = .asleep
    }

    public func systemDidWake() {
        isAsleep = false
        state = .system
    }

    // MARK: - Taking the fans

    private func acquire(_ speeds: [Double], now: TimeInterval) -> FanControlState {
        let count = speeds.count
        guard Int(smc.number("FNum") ?? 0) == count, count > 0 else { return .refused }
        var pending: [Control] = []
        for index in 0..<count {
            let keys = FanKeys(index: index)
            guard let mode = modeKey(keys),
                  let minimum = smc.number(keys.minimum), let maximum = smc.number(keys.maximum),
                  minimum >= 0, maximum > minimum
            else { return .refused }
            pending.append(Control(keys: keys, mode: mode, range: minimum...maximum, requested: minimum))
        }
        // Manual mode that Waft didn't set belongs to another app.
        if pending.contains(where: { smc.number($0.mode) == 1 }) {
            conflictUntil = now + Self.conflictPause
            return .otherApp
        }
        marker.isSet = true
        // Ask for every fan and its speed at once, so nobody waits for one fan's
        // confirmation before the next is even asked. `applyTargets` sends the speeds
        // again after that, in case the firmware ignored them while still automatic.
        var accepted: Set<FourCC> = []
        for (control, speed) in zip(pending, speeds) {
            touched.append(control.mode)
            guard (try? smc.write(control.mode, number: 1)) != nil else { continue }
            accepted.insert(control.mode)
            try? smc.write(control.keys.target, number: speed.clamped(to: control.range))
        }
        for control in pending {
            guard (accepted.contains(control.mode) && confirmManual(control.mode)) || unlock(control.mode) else {
                release()
                return .refused
            }
        }
        controls = pending
        return .waft
    }

    /// M1, M2 and M5 accept manual mode directly. Many M3 and M4 Macs refuse it until
    /// `Ftst` is set, after which macOS lets go of the fans within a few seconds.
    private func unlock(_ mode: FourCC) -> Bool {
        guard smc.number("Ftst") != nil else { return false }
        if !touched.contains("Ftst") { touched.append("Ftst") }
        guard (try? smc.write("Ftst", number: 1)) != nil else { return false }
        let started = waited
        while waited - started < Self.unlockTimeout {
            wait(Self.unlockRetry)
            if (try? smc.write(mode, number: 1)) != nil, confirmManual(mode) { return true }
        }
        return false
    }

    private func confirmManual(_ mode: FourCC) -> Bool {
        for _ in 0..<Int(Self.confirmTimeout / Self.poll) {
            if smc.number(mode) == 1 { return true }
            wait(Self.poll)
        }
        return false
    }

    private func wait(_ seconds: TimeInterval) {
        pause(seconds)
        waited += seconds
    }

    private func modeKey(_ keys: FanKeys) -> FourCC? {
        keys.modes.first { smc.number($0) != nil }
    }

    // MARK: - Holding the fans

    private func updateProtection(_ temperature: Double) {
        if temperature >= Self.ceiling { isProtecting = true }
        else if temperature < Self.recovered { isProtecting = false }
    }

    @discardableResult
    private func applyTargets(now: TimeInterval) -> FanControlState {
        for index in controls.indices {
            let control = controls[index]
            let target = isProtecting ? control.range.upperBound : control.requested
            if let written = control.written, abs(written - target) < 1 { continue }
            do {
                try smc.write(control.keys.target, number: target)
                controls[index].written = target
                settled = now + waited + Self.conflictGrace
            } catch {
                release()
                return .refused
            }
        }
        state = isProtecting ? .protecting : .waft
        return state
    }

    private func somethingElseChangedTheFans() -> Bool {
        var changed = false
        for index in controls.indices {
            if smc.number(controls[index].mode) != 1 { changed = true }
            if let written = controls[index].written, let target = smc.number(controls[index].keys.target),
               abs(target - written) > Self.tolerance {
                changed = true
                controls[index].written = nil
            }
        }
        return changed
    }

    private func forget() {
        controls = []
        touched = []
        isProtecting = false
        marker.isSet = false
        state = .system
    }
}
