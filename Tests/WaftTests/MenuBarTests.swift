import AppKit
import Testing
@testable import Waft

struct MenuBarTests {
    private func pair(_ temperature: String?, _ left: String, _ right: String) -> MenuBarReading {
        MenuBarReading(temperature: temperature, fans: [.init(name: "L", speed: left), .init(name: "R", speed: right)])
    }

    /// Other apps' items sit right beside it, and they'd move with every reading.
    @Test func numbersNeverChangeTheWidth() {
        let widths = [pair("45°", "1,500 rpm", "1,500 rpm"), pair("99°", "5,350 rpm", "5,780 rpm"), pair("–", "Off", "9,990 rpm")].map(\.width)
        #expect(Set(widths).count == 1)
        #expect(MenuBarReading(temperature: "9°").width == MenuBarReading(temperature: "88°").width)
        #expect(MenuBarReading(temperature: "9°", hasThreeDigits: true).width == MenuBarReading(temperature: "212°", hasThreeDigits: true).width)
    }

    /// Nothing is wider than it has to be: neither the fans while they're off, nor a temperature with two digits.
    @Test func itIsNarrowWhileTheFansAreOff() {
        let off = pair("49°", "Off", "Off").width, running = pair("49°", "1,500 rpm", "1,500 rpm").width
        #expect(off < running - 20)
        #expect(MenuBarReading(fans: [.init(name: "", speed: "Off")]).width < MenuBarReading(fans: [.init(name: "", speed: "4,900 rpm")]).width - 30)
        #expect(MenuBarReading(temperature: "49°").width < MenuBarReading(temperature: "49°", hasThreeDigits: true).width)
        // Everything that's drawn has to fit.
        for reading in [pair("49°", "Off", "Off"), pair("121°", "5,350 rpm", "Off")] {
            let wide = (reading.temperature! as NSString).size(withAttributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .medium)]).width
            #expect(wide <= MenuBarReading(temperature: reading.temperature, hasThreeDigits: reading.temperature!.count > 3).width)
        }
    }

    @Test func pictureFollowsTheMenuBarColour() {
        let image = pair("121°", "5,350 rpm", "5,780 rpm").image
        #expect(image.isTemplate)
        #expect(image.size.height <= 22)
        #expect(image.size.width < 100)
    }

    @Test func speedsAreShort() {
        #expect(FanNames.number(0) == "Off")
        #expect(FanNames.number(1000) != FanNames.speed(1000))
    }
}
