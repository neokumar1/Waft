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

    private func gain(_ samples: [Sample]) -> FanGain? { FanChange(at: start).gain(in: samples) }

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
        #expect(gain([]) == nil)
        #expect(!FanChange(at: start).isOver(at: start.addingTimeInterval(599)) && FanChange(at: start).isOver(at: start.addingTimeInterval(601)))
    }

    @Test func itSaysNothingUnlessTheComparisonIsFair() {
        #expect(gain(samples(watts: (30, 36))) == nil && gain(samples(watts: (36, 30))) == nil, "the Mac was busier in one of them")
        #expect(gain(samples(watts: (nil, nil))) == nil && gain(samples(watts: (30, nil))) == nil, "nobody knows how busy it was")
        #expect(gain(samples(rpm: (1800, 2200))) == nil, "the fans hardly changed")
        #expect(gain(samples(temperature: (81, 79.5))) == nil, "the temperature hardly moved")
        #expect(gain(samples(temperature: (72, 81))) == nil, "faster fans don't warm a Mac")
        #expect(gain(samples(fans: 0)) == nil)
        // It was still getting warmer when the fans changed.
        var rising = samples()
        for index in rising.indices where rising[index].date < start { rising[index].cpu! += rising[index].date.timeIntervalSince(start) / 6 }
        #expect(gain(rising) == nil)
        // It slept through most of the minute before.
        #expect(gain(samples().filter { !(-50 ... -2).contains($0.date.timeIntervalSince(start)) }) == nil)
        var missing = samples()
        for index in missing.indices { (missing[index].cpu, missing[index].gpu) = (nil, nil) }
        #expect(gain(missing) == nil)
    }

    /// Dragging the slider for a while is one change, compared with how it was before all of it.
    @Test func changesInQuickSuccessionCountAsOne() throws {
        var change = FanChange(at: start)
        for second in 1...10 { change = FanChange(at: start.addingTimeInterval(Double(second)), after: change) }
        #expect(change.gain(in: samples(until: 170)) == nil, "it settles only after the last one")
        #expect(abs(try #require(change.gain(in: samples(until: 180))).faster - 2900) < 1)
        // Once it has settled, the next one is new.
        let later = start.addingTimeInterval(300)
        #expect(FanChange(at: later, after: change) == FanChange(at: later))
    }
}
