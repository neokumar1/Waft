import Foundation
import Testing
@testable import WaftCore

@Suite struct WhatTheFansGained {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)

    /// A Mac that is steady for two minutes, gets another fan speed, takes 12 seconds to get there and 80 more to settle.
    private func samples(temperature: (Double, Double) = (81, 72), rpm: (Double, Double) = (1800, 4700), watts: (Double?, Double?) = (30, 31),
                         until end: TimeInterval = 200, every step: TimeInterval = 2, fans: Int = 2) -> [Sample] {
        stride(from: -120, through: end, by: step).map { time in
            let speed = min(max(time / 12, 0), 1), heat = min(max(time / 92, 0), 1), noise = sin(time) * 0.8
            return Sample(date: start.addingTimeInterval(time), cpu: temperature.0 + (temperature.1 - temperature.0) * heat + noise, gpu: 50,
                          fanRPM: (0..<fans).map { rpm.0 + (rpm.1 - rpm.0) * speed + Double($0) * 100 }, watts: time < 0 ? watts.0 : watts.1)
        }
    }

    private func outcome(_ samples: [Sample]) -> FanOutcome? { FanChange(at: start).outcome(in: samples) }
    private func gain(_ samples: [Sample]) -> FanGain? { if case .gain(let gain) = outcome(samples) { gain } else { nil } }

    @Test(arguments: [1, 2, 3]) func fasterFansCoolAndSlowerOnesWarm(fans: Int) throws {
        let faster = try #require(gain(samples(fans: fans)))
        #expect(abs(faster.cooler - 9) < 0.5 && abs(faster.faster - 2900) < 1)
        let slower = try #require(gain(samples(temperature: (72, 81), rpm: (4700, 1800), fans: fans)))
        #expect(abs(slower.cooler + 9) < 0.5 && abs(slower.faster + 2900) < 1)
        // While nobody is looking, Waft reads less often.
        #expect(gain(samples(every: 5, fans: fans)) != nil)
    }

    @Test func itWaitsUntilTheMacHasSettled() {
        #expect(gain(samples(until: 100)) == nil && gain(samples(until: 163)) == nil && gain(samples(until: 166)) != nil)
        #expect(outcome([]) == nil)
        // It says so from the moment the fans have really changed, and how long it still takes.
        #expect(outcome(samples(until: 0)) == nil && outcome(samples(until: 10)) == .comparing(10 / 165) && outcome(samples(until: 100)) == .comparing(100 / 165))
        #expect(!FanChange(at: start).isOver(at: start.addingTimeInterval(599)) && FanChange(at: start).isOver(at: start.addingTimeInterval(601)))
    }

    @Test func itSaysWhenThereIsNothingFairToCompare() {
        #expect(outcome(samples(watts: (30, 36))) == .busier)
        #expect(outcome(samples(watts: (36, 30))) == .unclear)
        #expect(outcome(samples(temperature: (72, 81))) == .unclear, "faster fans don't warm a Mac")
        // It's still getting warmer, so it hasn't had a quiet minute yet.
        var rising = samples()
        for index in rising.indices where rising[index].date > start { rising[index].cpu! += rising[index].date.timeIntervalSince(start) / 6 }
        #expect(outcome(rising) == .comparing(1))
    }

    /// That's worth knowing too: the quieter speed was just as good.
    @Test func itSaysWhenTheFansMadeNoDifference() throws {
        for (rpm, faster) in [((1800.0, 4700.0), 2900.0), ((4700, 1800), -2900)] {
            guard case .same(let found) = outcome(samples(temperature: (81, 79.5), rpm: rpm)) else { Issue.record("\(faster)"); continue }
            #expect(abs(found - faster) < 1)
        }
    }

    @Test func itSaysNothingWithoutAnythingToCompare() {
        #expect(outcome(samples(watts: (nil, nil))) == nil, "nobody knows how busy it was")
        #expect(outcome(samples(rpm: (1800, 2200))) == nil, "the fans hardly changed")
        #expect(outcome(samples(fans: 0)) == nil)
        // It was still getting warmer when the fans changed.
        var rising = samples()
        for index in rising.indices where rising[index].date < start { rising[index].cpu! += rising[index].date.timeIntervalSince(start) / 6 }
        #expect(outcome(rising) == nil)
        // It slept through most of the minute before.
        #expect(outcome(samples().filter { !(-50 ... -2).contains($0.date.timeIntervalSince(start)) }) == nil)
        var missing = samples()
        for index in missing.indices { (missing[index].cpu, missing[index].gpu) = (nil, nil) }
        #expect(outcome(missing) == nil)
    }

    /// Dragging the slider for a while is one change, compared with how it was before all of it.
    @Test func changesInQuickSuccessionCountAsOne() throws {
        var change = FanChange(at: start)
        for second in 1...10 { change = FanChange(at: start.addingTimeInterval(Double(second)), after: change) }
        #expect(change.outcome(in: samples(until: 170)) == .comparing(160 / 165), "it settles only after the last one")
        guard case .gain(let gain) = change.outcome(in: samples(until: 180)) else { Issue.record("it never settled"); return }
        #expect(abs(gain.faster - 2900) < 1)
        // Once it has settled, the next one is new.
        let later = start.addingTimeInterval(300)
        #expect(FanChange(at: later, after: change) == FanChange(at: later))
    }
}
