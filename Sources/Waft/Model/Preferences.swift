import Foundation
import Observation
import WaftCore

enum MenuBarContent: String, CaseIterable, Identifiable {
    case temperature, fanSpeed, both, icon
    var id: Self { self }
    var title: String {
        switch self {
        case .temperature: "Temperature"
        case .fanSpeed: "Fan speed"
        case .both: "Temperature and fan speed"
        case .icon: "Icon only"
        }
    }
}

/// Everything Waft remembers between launches.
@MainActor @Observable
final class Preferences {
    @ObservationIgnored private let defaults = UserDefaults.standard

    var usesFahrenheit: Bool { didSet { defaults.set(usesFahrenheit, forKey: "usesFahrenheit") } }
    var menuBar: MenuBarContent { didSet { defaults.set(menuBar.rawValue, forKey: "menuBar") } }
    var alertEnabled: Bool { didSet { defaults.set(alertEnabled, forKey: "alertEnabled") } }
    /// Always stored in Celsius.
    var alertTemperature: Double { didSet { defaults.set(alertTemperature, forKey: "alertTemperature") } }
    var alertSeconds: Int { didSet { defaults.set(alertSeconds, forKey: "alertSeconds") } }
    var systemOnBattery: Bool { didSet { defaults.set(systemOnBattery, forKey: "systemOnBattery") } }
    var fansLinked: Bool { didSet { defaults.set(fansLinked, forKey: "fansLinked") } }
    var showsAllSensors: Bool { didSet { defaults.set(showsAllSensors, forKey: "showsAllSensors") } }
    var smartWasOn: Bool { didSet { defaults.set(smartWasOn, forKey: "smartWasOn") } }
    var curve: FanCurve { didSet { defaults.set(try? JSONEncoder().encode(curve), forKey: "curve") } }

    init() {
        defaults.register(defaults: [
            "usesFahrenheit": Locale.current.measurementSystem == .us,
            "alertTemperature": 95.0, "alertSeconds": 30, "fansLinked": true,
        ])
        usesFahrenheit = defaults.bool(forKey: "usesFahrenheit")
        menuBar = defaults.string(forKey: "menuBar").flatMap(MenuBarContent.init) ?? .temperature
        alertEnabled = defaults.bool(forKey: "alertEnabled")
        alertTemperature = defaults.double(forKey: "alertTemperature")
        alertSeconds = defaults.integer(forKey: "alertSeconds")
        systemOnBattery = defaults.bool(forKey: "systemOnBattery")
        fansLinked = defaults.bool(forKey: "fansLinked")
        showsAllSensors = defaults.bool(forKey: "showsAllSensors")
        smartWasOn = defaults.bool(forKey: "smartWasOn")
        curve = defaults.data(forKey: "curve").flatMap { try? JSONDecoder().decode(FanCurve.self, from: $0) } ?? .standard
    }

    func value(_ celsius: Double) -> Double { usesFahrenheit ? celsius * 9 / 5 + 32 : celsius }
    func celsius(_ value: Double) -> Double { usesFahrenheit ? (value - 32) * 5 / 9 : value }

    /// For example "62°".
    func format(_ celsius: Double?) -> String {
        celsius.map { "\(Int(value($0).rounded()))°" } ?? "–"
    }

    /// Spelled out for VoiceOver.
    func spoken(_ celsius: Double?) -> String {
        celsius.map { "\(Int(value($0).rounded())) degrees \(usesFahrenheit ? "Fahrenheit" : "Celsius")" } ?? "no reading"
    }
}
