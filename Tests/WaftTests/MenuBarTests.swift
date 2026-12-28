import AppKit
import Testing
@testable import Waft

struct MenuBarTests {
    private func pair(_ temperature: String?, _ left: String, _ right: String) -> MenuBarReading {
        MenuBarReading(temperature: temperature, fans: [.init(name: "L", speed: left), .init(name: "R", speed: right)])
    }

    @Test func widthNeverChanges() {
        let widths = [pair("45°", "Off", "Off"), pair("121°", "1,500 rpm", "1,500 rpm"), pair("212°", "5,350 rpm", "5,780 rpm"), pair("–", "Off", "9,990 rpm")].map(\.width)
        #expect(Set(widths).count == 1)
        #expect(MenuBarReading(temperature: "9°").width == MenuBarReading(temperature: "121°").width)
        #expect(MenuBarReading(fans: [.init(name: "", speed: "Off")]).width == MenuBarReading(fans: [.init(name: "", speed: "4,900 rpm")]).width)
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
