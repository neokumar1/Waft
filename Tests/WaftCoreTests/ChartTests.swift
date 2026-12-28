import Foundation
import Testing
@testable import WaftCore

struct ChartTests {
    private func history(_ temperatures: [Double], every seconds: Double = 2) -> History {
        var history = History()
        for (index, value) in temperatures.enumerated() {
            history.append(Sample(date: Date(timeIntervalSinceReferenceDate: 1000 + Double(index) * seconds), cpu: value, gpu: value - 5, fanRPM: [], watts: nil))
        }
        return history
    }

    @Test func anHourBecomesAFewPoints() {
        let all = history((0..<1800).map { 50 + sin(Double($0) / 40) * 10 })
        #expect(all.thinned.count <= 182)
        #expect(all.thinned.last?.date == all.samples.last?.date)
        #expect(History().thinned.isEmpty)
        // The first minute shows everything there is.
        #expect(history([50, 51, 52, 53]).thinned.count == 4)
    }

    @Test func aSpikeNeverGoesMissing() {
        for spike in 100..<120 {
            var temperatures = [Double](repeating: 50, count: 300)
            temperatures[spike] = 99
            #expect(history(temperatures).thinned.contains { $0.cpu == 99 })
        }
    }

    /// Otherwise the line would shimmer with every reading.
    @Test func olderPointsStayWhereTheyAre() {
        let temperatures = (0..<800).map { 50 + Double($0 * 7919 % 13) }
        let before = history(Array(temperatures.prefix(600))).thinned.map(\.date), after = history(temperatures).thinned.map(\.date)
        #expect(after.starts(with: before.dropLast(2)))
    }

    @Test func scaleIsRoundAndHoldsEverything() throws {
        for (low, high) in [(56.2, 60.1), (31, 104), (45, 45), (88, 221), (59.9, 70), (0, 9), (-3, 2)] {
            let scale = try #require(ChartScale([low, high]))
            #expect(scale.range.contains(low) && scale.range.contains(high))
            #expect((2...5).contains(scale.marks.count))
            #expect(scale.marks.allSatisfy { $0.truncatingRemainder(dividingBy: 5) == 0 })
            #expect(scale.share(of: scale.range.lowerBound) == 0 && scale.share(of: scale.range.upperBound) == 1)
        }
        #expect(ChartScale([]) == nil)
    }
}
