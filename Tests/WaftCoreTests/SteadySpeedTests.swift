import Testing
import WaftCore

struct SteadySpeedTests {
    @Test func restsWhileAFanOnlyWobbles() {
        var speed = SteadySpeed()
        speed.update(1535)
        let first = speed.rpm
        for reading in [1528.0, 1541, 1533, 1526, 1549, 1537] {
            speed.update(reading)
            #expect(speed.rpm == first)
        }
    }

    @Test func followsRealChanges() {
        var speed = SteadySpeed()
        for reading in stride(from: 1500.0, through: 5400, by: 7) {
            speed.update(reading)
            #expect(abs(speed.rpm - reading) <= 15 && speed.rpm.truncatingRemainder(dividingBy: 10) == 0)
        }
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
