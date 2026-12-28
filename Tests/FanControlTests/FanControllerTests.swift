import Foundation
import Testing
@testable import FanControl
import PretendHardware
import WaftCore

@Suite struct TakingControl {
    @Test func setsBothFansDirectlyOnM1() {
        let rig = Rig()
        #expect(rig.set(3000, 3200) == .waft)
        #expect(rig.smc.target(0) == 3000 && rig.smc.target(1) == 3200)
        #expect(rig.smc.isManual(0) && rig.smc.isManual(1))
        #expect(rig.marker.isSet)
        #expect(rig.waited < 2)
    }

    @Test func unlocksOnM4AndCleansUpAfterwards() {
        let rig = Rig(FakeSMC(.m4))
        #expect(rig.set(3000, 3000) == .waft)
        #expect(rig.waited > 1 && rig.waited < 10)
        rig.controller.release()
        #expect(rig.smc.values["Ftst"] == 0)
        #expect(!rig.smc.isManual(0) && !rig.smc.isManual(1))
    }

    @Test func givesUpCleanlyWhenM4NeverUnlocks() {
        let smc = FakeSMC(.m4)
        smc.attemptsUntilUnlocked = 10_000
        let rig = Rig(smc)
        #expect(rig.set(3000, 3000) == .refused)
        #expect(smc.values["Ftst"] == 0)
        #expect(!rig.marker.isSet && !rig.controller.isControlling)
    }

    @Test func usesTheLowercaseModeKeyOnM5() {
        let rig = Rig(FakeSMC(.m5))
        #expect(rig.set(3000, 3000) == .waft)
        #expect(rig.smc.values["F0md"] == 1)
    }

    @Test(arguments: [(0.0, 1499.0), (-500, 1499), (99_999, 5348)])
    func clampsToTheRangeTheMacReports(request: Double, expected: Double) {
        let rig = Rig()
        rig.set(request, request)
        #expect(rig.smc.target(0) == expected)
    }

    @Test(arguments: [[], [3000], [3000, 3000, 3000], [Double.nan, 3000], [3000, .infinity]])
    func rejectsMalformedRequests(speeds: [Double]) {
        let rig = Rig()
        #expect(rig.controller.setSpeeds(speeds, now: rig.now) == .refused)
        #expect(!rig.smc.isManual(0) && !rig.controller.isControlling)
    }

    @Test func aMalformedRequestWhileControllingReleasesTheFans() {
        let rig = Rig()
        rig.set(3000, 3000)
        rig.controller.setSpeeds([.nan, 3000], now: rig.now)
        #expect(!rig.smc.isManual(0) && !rig.smc.isManual(1))
    }

    @Test func releasesWhenATargetIsRejected() {
        let smc = FakeSMC()
        smc.rejectsTargets = true
        let rig = Rig(smc)
        #expect(rig.set(3000, 3000) == .refused)
        #expect(!smc.isManual(0) && !rig.marker.isSet)
    }

    @Test func refusesOnAFanlessMac() {
        #expect(Rig(FakeSMC(fans: 0)).set(3000) == .refused)
    }
}

@Suite struct Heat {
    @Test func forcesMaximumWhenTooHotUntilCooled() {
        let rig = Rig()
        rig.set(1600, 1600)
        rig.temperature = 95
        rig.advance(1, keepingContact: [1600, 1600])
        #expect(rig.controller.state == .protecting)
        #expect(rig.smc.target(0) == 5348)
        rig.temperature = 90
        rig.advance(5, keepingContact: [1600, 1600])
        #expect(rig.smc.target(0) == 5348)
        rig.temperature = 84
        rig.advance(1, keepingContact: [1600, 1600])
        #expect(rig.controller.state == .waft)
        #expect(rig.smc.target(0) == 1600)
    }

    @Test func protectsEvenBetweenRequests() {
        let rig = Rig()
        rig.set(1600, 1600)
        rig.temperature = 99
        rig.advance(1)
        #expect(rig.smc.target(1) == 5348)
    }

    @Test func neverStartsWithoutATemperature() {
        let rig = Rig()
        rig.temperature = nil
        #expect(rig.set(3000, 3000) == .refused)
        #expect(!rig.smc.isManual(0))
    }

    /// Readings fail now and then, for example just after waking.
    @Test func aMissedTemperatureIsNoReasonToLetGo() {
        let rig = Rig()
        rig.set(3000, 3000)
        rig.temperature = nil
        #expect(rig.set(3000, 3000) == .waft)
        rig.advance(5, keepingContact: [3000, 3000])
        #expect(rig.controller.state == .waft && rig.smc.isManual(0))
        // But not for longer than it takes to notice that they've stopped.
        rig.advance(8, keepingContact: [3000, 3000])
        #expect(!rig.controller.isControlling && !rig.smc.isManual(0) && !rig.smc.isManual(1))
        #expect(rig.set(3000, 3000) == .refused)
    }

    @Test func releasesIfTemperaturesStop() {
        let rig = Rig()
        rig.set(3000, 3000)
        rig.temperature = nil
        rig.advance(12)
        #expect(!rig.controller.isControlling && !rig.smc.isManual(0))
    }
}

@Suite struct LettingGo {
    @Test func releasesWhenTheAppGoesQuiet() {
        let rig = Rig()
        rig.set(3000, 3000)
        rig.advance(10)
        #expect(rig.controller.isControlling)
        rig.advance(1)
        #expect(!rig.controller.isControlling)
        #expect(!rig.smc.isManual(0) && !rig.smc.isManual(1) && !rig.marker.isSet)
    }

    @Test func staysInControlWhileTheAppKeepsAsking() {
        let rig = Rig()
        rig.advance(120, keepingContact: [3000, 3000])
        #expect(rig.controller.state == .waft)
    }

    @Test func releasesForSleepAndWaitsForWake() {
        let rig = Rig()
        rig.set(3000, 3000)
        rig.controller.systemWillSleep()
        #expect(!rig.smc.isManual(0))
        #expect(rig.set(3000, 3000) == .asleep)
        #expect(!rig.smc.isManual(0))
        rig.controller.systemDidWake()
        #expect(rig.set(3000, 3000) == .waft)
    }

    @Test(arguments: [FakeSMC.Generation.m1, .m4, .m5])
    func aRestartedHelperRestoresTheFans(generation: FakeSMC.Generation) {
        let smc = FakeSMC(generation)
        let first = Rig(smc)
        first.set(3000, 3000)
        // The first helper is killed without a chance to clean up.
        let second = Rig(smc)
        second.marker.isSet = first.marker.isSet
        second.controller.recover()
        #expect(!smc.isManual(0) && !smc.isManual(1) && !second.marker.isSet)
        #expect(smc.values["Ftst"] ?? 0 == 0)
    }

    @Test func recoveryLeavesOtherAppsAlone() {
        let smc = FakeSMC()
        smc.values["F0Md"] = 1
        Rig(smc).controller.recover()
        #expect(smc.writes.isEmpty)
    }
}

@Suite struct OtherApps {
    @Test func makesNoChangesWhenAnotherAppHasTheFans() {
        let smc = FakeSMC()
        smc.values["F1Md"] = 1
        smc.values["F1Tg"] = 4000
        #expect(Rig(smc).set(2000, 2000) == .otherApp)
        #expect(smc.writes.isEmpty)
    }

    /// The other app only cares about one fan. The rest mustn't stay behind at Waft's speed, with
    /// nobody watching the temperature.
    @Test(arguments: [FakeSMC.Generation.m1, .m4, .m5])
    func leavesNothingBehindWhenItYields(generation: FakeSMC.Generation) {
        let rig = Rig(FakeSMC(generation))
        #expect(rig.set(2000, 2000) == .waft)
        for _ in 0..<3 {
            rig.smc.values["F0Tg"] = 4000
            rig.advance(1)
        }
        #expect(rig.controller.state == .otherApp)
        #expect(rig.set(2000, 2000) == .otherApp)
        #expect(!rig.smc.isManual(0) && !rig.smc.isManual(1))
        #expect(rig.smc.values["Ftst"] ?? 0 == 0)
        #expect(!rig.controller.isControlling && !rig.controller.isReleasePending && !rig.marker.isSet)
    }

    @Test func doesNotFightTheAppItYieldsTo() {
        let rig = Rig()
        rig.set(2000, 2000)
        rig.smc.rival = (fan: 0, target: 4000)
        for _ in 0..<3 {
            rig.smc.values["F0Tg"] = 4000
            rig.advance(1)
        }
        #expect(rig.controller.state == .otherApp)
        rig.advance(1)
        #expect(rig.smc.isManual(0) && rig.smc.target(0) == 4000, "the other app has it now")
        #expect(!rig.smc.isManual(1) && !rig.marker.isSet)
        let writes = rig.smc.writes.count
        rig.advance(60)
        #expect(rig.smc.writes.count == writes)
    }

    @Test func aStubbornFanGoesBackEvenWhileYielding() {
        let rig = Rig()
        rig.set(2000, 2000)
        rig.smc.ignoredReleases = 12
        for _ in 0..<3 {
            rig.smc.values["F0Tg"] = 4000
            rig.advance(1)
        }
        rig.advance(10)
        #expect(!rig.smc.isManual(1), "still at Waft's own speed, so it's Waft's to give back")
        #expect(!rig.controller.isReleasePending && !rig.marker.isSet)
    }

    @Test func takesTheFansBackAfterOneInterruption() {
        let rig = Rig()
        rig.set(2000, 2000)
        rig.smc.values["F0Md"] = 0
        rig.advance(1)
        #expect(rig.smc.isManual(0))
        #expect(rig.controller.state == .waft)
    }
}

@Suite struct SlowHardware {
    @Test(arguments: [0.0, 0.1, 0.3, 0.9])
    func holdsTheFansHoweverLateTheHardwareReports(latency: Double) {
        let rig = Rig()
        rig.smc.latency = latency
        #expect(rig.set(3000, 3000) == .waft)
        // A changing speed must not look like another app at work.
        for step in 0..<60 {
            let speed = 2000 + Double(step) * 50
            rig.advance(1, keepingContact: [speed, speed])
            #expect(rig.controller.state == .waft)
        }
    }

    @Test func givingUpNeverLeavesAFanBehind() {
        let rig = Rig()
        // Too slow to be confirmed, but the change still lands afterwards.
        rig.smc.latency = 2
        #expect(rig.set(3000, 3000) == .refused)
        rig.smc.elapse(10)
        #expect(!rig.smc.isManual(0) && !rig.smc.isManual(1))
    }
}

@Suite struct GivingFansBack {
    @Test func keepsTryingUntilTheHardwareConfirms() {
        let rig = Rig()
        rig.set(3000, 3000)
        rig.smc.ignoredReleases = 9
        rig.controller.release()
        #expect(rig.controller.isReleasePending && rig.marker.isSet, "a restart must know the job isn't done")
        rig.advance(3)
        #expect(!rig.smc.isManual(0) && !rig.smc.isManual(1))
        #expect(!rig.controller.isReleasePending && !rig.marker.isSet)
    }

    @Test func doesNotFightAnotherAppForever() {
        let rig = Rig()
        rig.set(3000, 3000)
        rig.smc.ignoredReleases = .max
        rig.controller.release()
        rig.advance(60)
        #expect(!rig.controller.isReleasePending)
        let writes = rig.smc.writes.count
        rig.advance(10)
        #expect(rig.smc.writes.count == writes)
    }

    @Test func aSlowUnlockIsNotLostContact() {
        let smc = FakeSMC(.m4)
        smc.attemptsUntilUnlocked = 96
        let rig = Rig(smc)
        #expect(rig.set(3000, 3000) == .waft)
        rig.advance(2)
        #expect(rig.controller.isControlling)
    }

    @Test func aFailedRequestLeavesAnotherAppsFansAlone() {
        let rig = Rig()
        rig.smc.values["F0Md"] = 1
        rig.temperature = nil
        #expect(rig.set(3000, 3000) == .refused)
        rig.temperature = 60
        #expect(rig.controller.setSpeeds([.nan], now: rig.now) == .refused)
        #expect(rig.smc.isManual(0) && rig.smc.writes.isEmpty)
    }
}

@Suite struct Speed {
    @Test func asksForBothFansAndTheirSpeedsBeforeWaiting() {
        let rig = Rig()
        rig.controller.setSpeeds([5348, 5348], now: rig.now)
        let first = rig.smc.writes.prefix(4).map(\.0.description)
        #expect(first == ["F0Md", "F0Tg", "F1Md", "F1Tg"])
        // One confirmation delay, not one per fan.
        #expect(rig.waited < 0.4)
    }

    @Test func changingSpeedWhileControllingDoesNotWait() {
        let rig = Rig()
        rig.set(5348, 5348)
        let before = rig.waited
        #expect(rig.set(1499, 1499) == .waft)
        #expect(rig.waited == before)
    }
}
