import Testing
import WaftCore

struct SteadySpeedTests {
    /// What the left fan of a 16-inch MacBook Pro reads every two seconds while macOS keeps it at about 1,520 rpm.
    private let steady: [Double] = [
        1508, 1485, 1523, 1505, 1519, 1516, 1526, 1480, 1529, 1509, 1526, 1517, 1520, 1553, 1529, 1541, 1537, 1522, 1517, 1536,
        1491, 1539, 1553, 1462, 1508, 1548, 1541, 1498, 1524, 1547, 1515, 1513, 1534, 1543, 1503, 1523, 1481, 1531, 1531, 1540,
        1526, 1495, 1493, 1524, 1486, 1543, 1533, 1521, 1506, 1516, 1552, 1538, 1525, 1533, 1482, 1532, 1516, 1548, 1523, 1482]

    @Test func restsWhileAFanHoldsItsPace() {
        var speed = SteadySpeed()
        let shown = steady.map { speed.update($0); return speed.rpm }
        #expect(zip(shown, shown.dropFirst()).count { $0 != $1 } <= 5)
        #expect(shown.allSatisfy { abs($0 - 1520) <= 20 })
    }

    /// The first reading after a change can be far off, and mustn't count for longer than the others.
    @Test func settlesSoonAfterAChange() {
        var speed = SteadySpeed()
        speed.update(1580)
        for reading in steady.prefix(6) { speed.update(reading) }
        #expect(abs(speed.rpm - 1520) <= 10)
    }

    @Test func showsRealChangesAtOnce() {
        var speed = SteadySpeed()
        for reading in [1500.0, 1580, 3000, 5400, 1500] {
            speed.update(reading)
            #expect(speed.rpm == reading)
        }
    }

    @Test func followsSlowChanges() {
        var speed = SteadySpeed()
        for reading in stride(from: 1500.0, through: 5400, by: 7) {
            speed.update(reading)
            #expect(abs(speed.rpm - reading) <= 70 && speed.rpm.truncatingRemainder(dividingBy: 10) == 0)
        }
        // And ends up where the fan does.
        for _ in 1...20 { speed.update(5400) }
        #expect(abs(speed.rpm - 5400) <= 15)
    }

    /// "Off" has to mean off, and nothing else.
    @Test func offIsExact() {
        var speed = SteadySpeed()
        for (reading, shown) in [(0.0, 0.0), (4, 10), (0, 0), (1500, 1500), (0.4, 0)] {
            speed.update(reading)
            #expect(speed.rpm == shown)
        }
    }
}
