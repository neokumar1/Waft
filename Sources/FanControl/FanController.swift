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

    private struct Control {
        var keys: FanKeys
        var mode: FourCC
        var range: ClosedRange<Double>
        var requested: Double
        /// What the SMC reported back after the last write.
        var written: Double?
    }

    private let smc: SMCPort
    private let marker: ControlMarker
    private let hottest: () -> Double?
    private let pause: (TimeInterval) -> Void

    private var controls: [Control] = []
    private var lastContact = Date.distantPast
    private var lastTemperature = Date.distantPast
    private var usedUnlock = false
    private var isProtecting = false
    private var isAsleep = false
    private var conflicts: [Date] = []
    private var conflictUntil = Date.distantPast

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
        usedUnlock = true
        release()
    }

    @discardableResult
    public func setSpeeds(_ speeds: [Double], now: Date) -> FanControlState {
        guard !isAsleep else { return .asleep }
        guard now >= conflictUntil else { return .otherApp }
        if isReleasePending { release() }
        guard !speeds.isEmpty, speeds.allSatisfy(\.isFinite) else {
            releaseIfControlling()
            return .refused
        }
        guard let temperature = hottest() else {
            // Without a temperature there is no way to protect the Mac, so don't start.
            releaseIfControlling()
            return .refused
        }
        lastTemperature = now
        lastContact = now

        if !isControlling {
            waited = 0
            switch acquire(count: speeds.count, now: now) {
            case .waft:
                lastContact = now.addingTimeInterval(waited)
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
        updateProtection(temperature)
        return applyTargets()
    }

    /// Call about once a second while controlling.
    public func tick(now: Date) {
        if isReleasePending { release() }
        guard isControlling else { return }
        if now.timeIntervalSince(lastContact) > HelperInfo.contactTimeout {
            release()
            return
        }
        if let temperature = hottest() {
            lastTemperature = now
            updateProtection(temperature)
        } else if now.timeIntervalSince(lastTemperature) > HelperInfo.contactTimeout {
            release()
            return
        }
        if somethingElseChangedTheFans() {
            conflicts = conflicts.filter { now.timeIntervalSince($0) < Self.conflictWindow } + [now]
            if conflicts.count >= Self.conflictLimit {
                conflicts = []
                conflictUntil = now.addingTimeInterval(Self.conflictPause)
                // The other app owns the fans now, so leave its settings alone.
                forget()
                state = .otherApp
                return
            }
            for control in controls { try? smc.write(control.mode, number: 1) }
        }
        applyTargets()
    }

    /// Gives every fan back to macOS.
    public func release() {
        let count = Int(smc.number("FNum") ?? 0).clamped(to: 0...9)
        var held = (0..<count).compactMap { modeKey(FanKeys(index: $0)) }
        if usedUnlock { held.append("Ftst") }
        for _ in 0..<3 {
            held = held.filter { smc.number($0) == 1 }
            for key in held { try? smc.write(key, number: 0) }
        }
        let hadUnlock = usedUnlock
        let isStuck = held.contains { smc.number($0) == 1 }
        releaseAttempts = isStuck ? releaseAttempts + 1 : 0
        // After this long, whatever holds the fans is more likely another app than a missed write.
        isReleasePending = isStuck && releaseAttempts < Self.releaseLimit
        forget()
        if isReleasePending {
            // Remember, even if this process dies, that the fans still have to go back.
            marker.isSet = true
            usedUnlock = hadUnlock
        }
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

    private func acquire(count: Int, now: Date) -> FanControlState {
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
            conflictUntil = now.addingTimeInterval(Self.conflictPause)
            return .otherApp
        }
        marker.isSet = true
        for control in pending {
            guard takeManualMode(control.mode) else {
                release()
                return .refused
            }
        }
        controls = pending
        return .waft
    }

    /// M1, M2 and M5 accept manual mode directly. Many M3 and M4 Macs refuse it until
    /// `Ftst` is set, after which macOS lets go of the fans within a few seconds.
    private func takeManualMode(_ mode: FourCC) -> Bool {
        if (try? smc.write(mode, number: 1)) != nil, smc.number(mode) == 1 { return true }
        guard smc.number("Ftst") != nil, (try? smc.write("Ftst", number: 1)) != nil else { return false }
        usedUnlock = true
        for _ in 0..<Int(Self.unlockTimeout / Self.unlockRetry) {
            pause(Self.unlockRetry)
            waited += Self.unlockRetry
            if (try? smc.write(mode, number: 1)) != nil, smc.number(mode) == 1 { return true }
        }
        return false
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
    private func applyTargets() -> FanControlState {
        for index in controls.indices {
            let control = controls[index]
            let target = isProtecting ? control.range.upperBound : control.requested
            if let written = control.written, abs(written - target) < 1 { continue }
            do {
                try smc.write(control.keys.target, number: target)
                controls[index].written = smc.number(control.keys.target)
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
               abs(target - written) >= 1 {
                changed = true
                controls[index].written = nil
            }
        }
        return changed
    }

    private func forget() {
        controls = []
        usedUnlock = false
        isProtecting = false
        marker.isSet = false
        state = .system
    }
}
