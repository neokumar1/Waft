import Testing
@testable import WaftCore

@Suite struct WindingDown {
    let windDown = WindDown(from: [1, 0.4])

    @Test func slowsSmoothlyThenWaitsThenLetsGo() throws {
        #expect(windDown.levels(after: 0, temperature: 50) == [1, 0.4])
        var last = 1.0
        for step in 1...12 {
            let level = try #require(windDown.levels(after: Double(step) * 0.25, temperature: 50))[0]
            #expect(level < last && last - level < 0.2)
            last = level
        }
        #expect(windDown.levels(after: 3, temperature: 50) == [0, 0])
        #expect(windDown.levels(after: 12.9, temperature: 50) == [0, 0])
        #expect(windDown.levels(after: 13, temperature: 50) == nil)
    }

    @Test func aHotMacGetsItsFansBackAtOnce() {
        #expect(windDown.levels(after: 0, temperature: 85) == nil)
        #expect(windDown.levels(after: 5, temperature: 90) == nil)
        #expect(windDown.levels(after: 0, temperature: nil) == nil)
    }
}

@MainActor @Suite struct NewestClickWins {
    @Test func aClickDuringARequestIsSentNext() async {
        let runner = LatestOnly()
        var wanted = "system", sent: [String] = []
        let (gate, open) = AsyncStream<Void>.makeStream()
        let first = Task { @MainActor in
            await runner.run {
                sent.append(wanted)
                if sent.count == 1 { for await _ in gate { break } }
            }
        }
        while sent.isEmpty { await Task.yield() }
        for mode in ["smart", "manual", "max"] {
            wanted = mode
            await runner.run { sent.append("wrong") }
        }
        open.yield()
        await first.value
        #expect(sent == ["system", "max"])
    }
}

@Suite struct Notches {
    @Test func catchesNearbyAndLeavesTheRestAlone() {
        #expect(FanNotch.snapped(0.26) == 0.25)
        #expect(FanNotch.snapped(0.49) == 0.5)
        #expect(FanNotch.snapped(0.35) == 0.35)
        #expect(FanNotch.snapped(1.2) == 1)
        #expect(FanNotch.isOn(0.75) && !FanNotch.isOn(0.7))
    }

    @Test func stepsBetweenNotches() {
        #expect(FanNotch.next(from: 0.3, up: true) == 0.5)
        #expect(FanNotch.next(from: 0.5, up: false) == 0.25)
        #expect(FanNotch.next(from: 1, up: true) == 1)
        #expect(FanNotch.next(from: 0, up: false) == 0)
    }
}
