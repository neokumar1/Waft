import AppKit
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

    static func choices(hasFans: Bool) -> [Self] { hasFans ? allCases : [.temperature, .icon] }
    /// What it comes to on this Mac. Settings can come from one that has fans.
    func shown(hasFans: Bool) -> Self { Self.choices(hasFans: hasFans).contains(self) ? self : .temperature }
}

enum Appearance: String, CaseIterable, Identifiable {
    case automatic, light, dark
    var id: Self { self }
    var title: String {
        switch self {
        case .automatic: "Automatic"
        case .light: "Light"
        case .dark: "Dark"
        }
    }

    /// Nil follows the Mac.
    var name: NSAppearance.Name? {
        switch self {
        case .automatic: nil
        case .light: .aqua
        case .dark: .darkAqua
        }
    }

    /// Changes every window, menu and alert at once.
    @MainActor func apply() { NSApp?.appearance = name.flatMap(NSAppearance.init(named:)) }
}

/// Everything Waft remembers between launches.
@MainActor @Observable
final class Preferences {
    @ObservationIgnored private let defaults: UserDefaults

    var appearance: Appearance {
        didSet {
            defaults.set(appearance.rawValue, forKey: "appearance")
            appearance.apply()
        }
    }
    var usesFahrenheit: Bool { didSet { defaults.set(usesFahrenheit, forKey: "usesFahrenheit") } }
    /// Whether opening Waft shows only the menu bar item. Otherwise it opens its window and stays in the Dock.
    var staysInMenuBar: Bool { didSet { defaults.set(staysInMenuBar, forKey: "staysInMenuBar") } }
    var menuBar: MenuBarContent { didSet { defaults.set(menuBar.rawValue, forKey: "menuBar") } }
    var alertEnabled: Bool { didSet { defaults.set(alertEnabled, forKey: "alertEnabled") } }
    /// Always stored in Celsius.
    var alertTemperature: Double { didSet { defaults.set(alertTemperature, forKey: "alertTemperature") } }
    var alertSeconds: Int { didSet { defaults.set(alertSeconds, forKey: "alertSeconds") } }
    var systemOnBattery: Bool { didSet { defaults.set(systemOnBattery, forKey: "systemOnBattery") } }
    var fansLinked: Bool { didSet { defaults.set(fansLinked, forKey: "fansLinked") } }
    /// Whether the main window has its sidebar open.
    var showsTemperatures: Bool { didSet { defaults.set(showsTemperatures, forKey: "showsTemperatures") } }
    var showsAllSensors: Bool { didSet { defaults.set(showsAllSensors, forKey: "showsAllSensors") } }
    /// Whether the first steps have been shown.
    var isWelcomed: Bool { didSet { defaults.set(isWelcomed, forKey: "isWelcomed") } }
    /// The version of Waft whose installer has been dealt with.
    @ObservationIgnored var cleanedUpAfter: String? { didSet { defaults.set(cleanedUpAfter, forKey: "cleanedUpAfter") } }
    var smartWasOn: Bool { didSet { defaults.set(smartWasOn, forKey: "smartWasOn") } }
    /// Off unless someone turns it on, because it's the only time Waft would use the internet by itself.
    var checksForUpdates: Bool { didSet { defaults.set(checksForUpdates, forKey: "checksForUpdates") } }
    @ObservationIgnored var lastUpdateCheck: Date { didSet { defaults.set(lastUpdateCheck, forKey: "lastUpdateCheck") } }
    /// The Mac on which someone agreed to try fan control before anyone had confirmed the model.
    @ObservationIgnored var acceptedModel: String? { didSet { defaults.set(acceptedModel, forKey: "acceptedModel") } }
    /// The Mac on which Waft has already asked how it went.
    @ObservationIgnored var invitedModel: String? { didSet { defaults.set(invitedModel, forKey: "invitedModel") } }
    /// The newest crash that Waft has offered to report.
    @ObservationIgnored var lastCrash: Date { didSet { defaults.set(lastCrash, forKey: "lastCrash") } }
    var curve: FanCurve { didSet { defaults.set(try? JSONEncoder().encode(curve), forKey: "curve") } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // Someone who has already chosen something before there were first steps knows their way
        // around. From now on this is written down, because a new person may choose something early.
        let isInUse = ["acceptedModel", "menuBar", "smartWasOn", "showsTemperatures", "appearance", "curve"].contains { defaults.object(forKey: $0) != nil }
        let isWelcomed = defaults.object(forKey: "isWelcomed") as? Bool ?? isInUse
        defaults.set(isWelcomed, forKey: "isWelcomed")
        self.isWelcomed = isWelcomed
        cleanedUpAfter = defaults.string(forKey: "cleanedUpAfter")
        defaults.register(defaults: [
            // As chosen in System Settings, which can differ from what's usual in the region.
            "usesFahrenheit": UnitTemperature(forLocale: .current) == .fahrenheit,
            "alertTemperature": 95.0, "alertSeconds": 30, "fansLinked": true, "staysInMenuBar": true,
        ])
        appearance = defaults.string(forKey: "appearance").flatMap(Appearance.init) ?? .automatic
        usesFahrenheit = defaults.bool(forKey: "usesFahrenheit")
        staysInMenuBar = defaults.bool(forKey: "staysInMenuBar")
        menuBar = defaults.string(forKey: "menuBar").flatMap(MenuBarContent.init) ?? .temperature
        alertEnabled = defaults.bool(forKey: "alertEnabled")
        alertTemperature = defaults.double(forKey: "alertTemperature")
        alertSeconds = defaults.integer(forKey: "alertSeconds")
        systemOnBattery = defaults.bool(forKey: "systemOnBattery")
        fansLinked = defaults.bool(forKey: "fansLinked")
        showsTemperatures = defaults.bool(forKey: "showsTemperatures")
        showsAllSensors = defaults.bool(forKey: "showsAllSensors")
        smartWasOn = defaults.bool(forKey: "smartWasOn")
        checksForUpdates = defaults.bool(forKey: "checksForUpdates")
        lastUpdateCheck = defaults.object(forKey: "lastUpdateCheck") as? Date ?? .distantPast
        acceptedModel = defaults.string(forKey: "acceptedModel")
        invitedModel = defaults.string(forKey: "invitedModel")
        lastCrash = defaults.object(forKey: "lastCrash") as? Date ?? .distantPast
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
