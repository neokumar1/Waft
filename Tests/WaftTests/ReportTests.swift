import Foundation
import IOKit
import Testing
import WaftCore
import WaftStage
@testable import Waft

/// A crash report shaped like the ones macOS writes, with made-up private details in it.
private let crashFile = Data("""
{"app_name":"Waft","timestamp":"2026-12-27 17:00:42.00 -0600","app_version":"0.9.0","build_version":"9","bug_type":"309","os_version":"macOS 27.2.1 (26B131)","incident_id":"SECRET-INCIDENT","name":"Waft"}
{
  "userID": 501, "crashReporterKey": "SECRET-KEY", "bootSessionUUID": "SECRET-BOOT", "modelCode": "MacBookPro18,2",
  "procPath": "/Users/secretname/Applications/Waft.app/Contents/MacOS/Waft", "parentProc": "SecretEditor",
  "exception": {"codes":"0x1, 0x104660d78","rawCodes":[1,4368764280],"type":"EXC_BREAKPOINT","signal":"SIGTRAP"},
  "termination": {"indicator":"Trace/BPT trap: 5","details":["Referenced from: /Users/secretname/thing.dylib"]},
  "asi": {"libswiftCore.dylib":["/Users/secretname/Waft/AppModel.swift:12: Fatal error"]},
  "faultingThread": 1,
  "threads": [
    {"frames":[{"imageOffset":1,"symbol":"idle","symbolLocation":4,"imageIndex":1}]},
    {"triggered":true,"frames":[
      {"imageOffset":3448,"symbol":"AppModel.tick()","symbolLocation":32,"imageIndex":0},
      {"imageOffset":3200,"imageIndex":0},
      {"imageOffset":204156,"symbol":"start","symbolLocation":6652,"imageIndex":1}]}],
  "usedImages": [
    {"path":"/Users/secretname/Applications/Waft.app/Contents/MacOS/Waft","name":"Waft","uuid":"SECRET-IMAGE"},
    {"path":"/usr/lib/dyld","name":"dyld"}]
}
""".utf8)

@MainActor struct ReportTests {
    private func report(chip: String = "M1 Max", crash: CrashSummary? = nil, events: [Event] = []) -> ProblemReport {
        let mac = MacIdentity(computerName: "Secretname’s Hidden Mac", marketingName: "MacBook Pro (16-inch, 2021)", modelIdentifier: "MacBookPro18,2",
                              chip: chip, cpuCores: 10, gpuCores: 24, memoryGB: 32, fanCount: 2, colorCode: 1)
        let sensors = SensorCatalog.named(chip: chip) + [Sensor(key: "TDVx", name: "TDVx", group: .other, isNamed: false)]
        return ProblemReport(mac: mac, mode: .max, control: .waft, helper: .installed,
                             fans: (0..<2).map { Fan(id: $0, rpm: 5348, minimum: 1499, maximum: 5776) }, sensors: sensors,
                             temperatures: Dictionary(uniqueKeysWithValues: sensors.map { ($0.key, 104.6) }),
                             events: events.map { EventLog.Entry(date: .now, event: $0) }, crash: crash)
    }

    @Test func crashKeepsOnlyTheTechnicalPart() throws {
        let crash = try #require(CrashSummary(data: crashFile, date: .now))
        #expect(crash.process == "Waft" && crash.version == "0.9.0 (9)" && crash.kind == "EXC_BREAKPOINT SIGTRAP")
        #expect(crash.steps == ["Waft: AppModel.tick() + 32", "Waft: + 3200", "dyld: start + 6652"])
        // Someone else's crash, a file cut short, and something that isn't a crash at all.
        #expect(CrashSummary(data: Data(String(decoding: crashFile, as: UTF8.self).replacing("\"app_name\":\"Waft\"", with: "\"app_name\":\"Notes\"").utf8), date: .now) == nil)
        #expect(CrashSummary(data: crashFile.prefix(400), date: .now) == nil)
        #expect(CrashSummary(data: Data("hello".utf8), date: .now) == nil)
    }

    @Test func findsTheNewestCrashOfWaftAlone() throws {
        let folder = URL.temporaryDirectory.appending(path: "waft-tests-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        #expect(CrashSummary.latest(in: [folder, folder.appending(path: "missing")]) == nil)
        func write(_ name: String, daysAgo: Double, version: String = "0.9.0") throws {
            let file = folder.appending(path: name)
            try Data(String(decoding: crashFile, as: UTF8.self).replacing("\"0.9.0\"", with: "\"\(version)\"").utf8).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: Date.now.addingTimeInterval(-daysAgo * 86_400)], ofItemAtPath: file.path)
        }
        try write("Waft-2026-12-01-120000.ips", daysAgo: 20)
        #expect(CrashSummary.latest(in: [folder]) == nil)
        try write("Waft-2026-12-20-120000.ips", daysAgo: 3, version: "0.8.0")
        try write("Waft-2026-12-26-120000.ips", daysAgo: 1)
        try write("Wafting-2026-12-27-120000.ips", daysAgo: 0, version: "7.0")
        // Cut short, so the one before it counts.
        try Data(crashFile.prefix(300)).write(to: folder.appending(path: "Waft-2026-12-27-120000.ips"))
        #expect(CrashSummary.latest(in: [folder])?.version == "0.9.0 (9)")
    }

    @Test func nothingPersonalIsShared() throws {
        let everyEvent: [Event] = [.opened, .chose(.max), .fans(.protecting), .arrived(seconds: 4.23), .problem(.refused), .helper(.outdated), .helperFailed(code: 3), .noStage]
        let text = report(crash: CrashSummary(data: crashFile, date: .now), events: everyEvent).text(what: "")
        for secret in ["secret", "hidden", "/users/", "/private/", ".app"] { #expect(!text.lowercased().contains(secret), "\(secret) is in the report") }
        // What it's for.
        for fact in ["Waft \(Project.version)", "MacBookPro18,2", "M1 Max", "5348 rpm", "Tp01 105", "Chose Max", "AppModel.tick()"] { #expect(text.contains(fact), "\(fact) is missing") }
        #expect(!text.contains("TDVx") && text.contains("1 more without a name"))
    }

    @Test func thisMacStaysAnonymous() async throws {
        let (mac, sensors) = await SensorReader().identify()
        let model = AppModel(mac: mac)
        #expect((await model.report()) == nil, "A report before the first reading would be misleading")
        await model.tick()
        model.events.note(.opened)
        var report = try #require(await model.report())
        report.sensors = sensors
        let text = report.text(what: "")
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        defer { IOObjectRelease(service) }
        let codes = [kIOPlatformSerialNumberKey, kIOPlatformUUIDKey].map { IORegistryEntryCreateCFProperty(service, $0 as CFString, nil, 0)?.takeRetainedValue() as? String }
        for secret in [NSUserName(), NSFullUserName(), mac.computerName, NSHomeDirectory(), ProcessInfo.processInfo.hostName] + codes.compactMap({ $0 }) where secret.count > 2 {
            #expect(text.range(of: "\\b\(NSRegularExpression.escapedPattern(for: secret))\\b", options: .regularExpression) == nil, "The report gives this Mac away")
        }
    }

    /// The fields as GitHub will read them.
    private func fields(_ link: URL) -> [String: String] {
        Dictionary(uniqueKeysWithValues: (URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems ?? []).map { ($0.name, $0.value ?? "") })
    }

    /// The address of the login page that a signed-out visitor is sent through.
    private func isAccepted(_ link: URL) -> Bool {
        (link.absoluteString.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "").count <= ProblemReport.longestLink
    }

    @Test func anEverydayReportNeedsNoPasting() throws {
        let what = String(repeating: "I picked Max and only one fan sped up. ", count: 6)
        let events = Array(repeating: Event.arrived(seconds: 12.5), count: 40)
        for chip in ["M1 Max", "M2 Pro", "M3", "M4 Max", "M5 Max", "M6", "A18 Pro"] {
            let report = report(chip: chip, events: events)
            let form = report.form(what: what)
            #expect(form.clipboard == nil, "The report for \(chip) is \(report.details.count) characters")
            #expect(isAccepted(form.link))
            #expect(fields(form.link) == ["template": "problem.yml", "title": String(what.prefix(70)), "what": what, "details": report.details])
        }
    }

    @Test func longReportsUseTheClipboard() throws {
        let report = report(crash: CrashSummary(data: crashFile, date: .now))
        let long = report.form(what: String(repeating: "Fans + noise & heat? ", count: 100))
        #expect(isAccepted(long.link) && long.clipboard == report.details)
        #expect(fields(long.link)["what"]?.hasPrefix("Fans + noise & heat? ") == true)
        #expect(fields(long.link)["details"]?.contains("⌘V") == true)
        let story = String(repeating: "It got loud, then quiet. ", count: 1000)
        let longest = report.form(what: story)
        #expect(isAccepted(longest.link) && longest.clipboard == story + "\n\n" + report.details)
    }

    private static let project = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    /// GitHub drops anything it has no field for, without a word.
    @Test func theFormsHaveAFieldForEverythingWaftFillsIn() throws {
        for kind in [ProblemReport.Kind.problem, .macWorks] {
            var report = self.report()
            report.kind = kind
            let filled = fields(report.form(what: "It got loud").link)
            #expect(Set(filled.keys) == ["template", "title", "what", "details"])
            let name = try #require(filled["template"])
            let form = try String(contentsOf: Self.project.appending(path: ".github/ISSUE_TEMPLATE/\(name)"), encoding: .utf8)
            for field in ["what", "details"] { #expect(form.contains(" id: \(field)\n"), "\(name) has no field called \(field)") }
        }
    }

    /// Changing the address in Project.swift isn't enough: people follow the ones on GitHub too.
    @Test func everyAddressIsWaftsOwn() throws {
        let files = ["README.md", "CONTRIBUTING.md", "SECURITY.md", "CODE_OF_CONDUCT.md", "CHANGELOG.md", ".github/ISSUE_TEMPLATE/config.yml"]
        #expect(Project.owner != "OWNER")
        for name in files {
            let text = try String(contentsOf: Self.project.appending(path: name), encoding: .utf8)
            #expect(!text.contains("OWNER"), "\(name)")
            for address in text.matches(of: /github\.com\/([\w.-]+\/[Ww]aft)\b/) {
                #expect(address.1 == "\(Project.owner)/\(Project.repository)", "\(name)")
            }
        }
    }

    /// Without these, the icon stays bright blue when the rest of the Dock is dark, clear or tinted.
    @Test func theIconHasEveryLook() throws {
        let tool = Process(), output = Pipe()
        tool.executableURL = URL(filePath: "/usr/bin/assetutil")
        tool.arguments = ["-I", Self.project.appending(path: "Support/Assets.car").path]
        tool.standardOutput = output
        try tool.run()
        let data = try output.fileHandleForReading.readToEnd() ?? Data()
        let items = try #require(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let looks = items.filter { $0["AssetType"] as? String == "IconImageStack" && $0["Name"] as? String == "AppIcon" }.compactMap { $0["Appearance"] as? String }
        #expect(Set(looks) == ["NSAppearanceNameAqua", "NSAppearanceNameDarkAqua", "ISAppearanceTintable"])
    }

    @Test func untestedMacsSaySoOnce() throws {
        let settings = try TemporarySettings(), defaults = settings.defaults
        defer { settings.remove() }
        func model(_ identifier: String, _ name: String) -> AppModel {
            let mac = MacIdentity(computerName: "Mac", marketingName: name, modelIdentifier: identifier, chip: "M4", cpuCores: 10, gpuCores: 10, memoryGB: 16, fanCount: 1, colorCode: nil)
            return AppModel(preferences: Preferences(defaults: defaults), mac: mac, body: MacBodies.body(model: identifier, marketingName: name))
        }
        #expect(!model("MacBookPro18,2", "MacBook Pro (16-inch, 2021)").needsNotice && !model("Mac16,10", "Mac mini (2024)").needsNotice)
        #expect(!model("Mac17,2", "MacBook Pro (14-inch, M5)").needsNotice)
        // One chip says nothing about another in the same case.
        #expect(model("Mac16,1", "MacBook Pro (14-inch, 2024)").needsNotice)
        #expect(model("Mac99,1", "MacBook Pro (99-inch, 2040)").needsNotice)
        let mini = model("Mac16,11", "Mac mini (2024)")
        #expect(mini.needsNotice)
        mini.select(.max)
        #expect(mini.isShowingFanPrompt && mini.mode == .system)
        mini.preferences.acceptedModel = "Mac16,11"
        #expect(!mini.needsNotice && !model("Mac16,11", "Mac mini (2024)").needsNotice)
        // Moving to another Mac with the same settings asks again.
        #expect(model("Mac16,9", "Mac Studio (2025)").needsNotice)
    }
}

@MainActor struct UpdateTests {
    @Test func versionsCompareByNumber() throws {
        let version = { (text: String) in try #require(Version(text)) }
        #expect(try version("0.10.0") > version("0.9.2") && version("v1.0") == version("1.0.0") && version("0.9.1") > version("0.9"))
        for wrong in ["", "v", "latest", "1..2", "0.9.0-beta", "-1.0", "1.2.3.4.5"] { #expect(Version(wrong) == nil, "\(wrong)") }
    }

    private func check(_ status: Int, _ body: String, before: UpdateChecker? = nil) async -> UpdateChecker.State {
        let checker = UpdateChecker(installed: "0.9.0") { request in
            (Data(body.utf8), HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
        }
        await checker.check()
        return checker.state
    }

    @Test func findsNewerVersionsOnly() async throws {
        #expect(await check(200, #"{"tag_name":"v0.9.1","body":"notes"}"#) == .available(try #require(Version("0.9.1"))))
        #expect(await check(200, #"{"tag_name":"v0.9.0"}"#) == .current)
        #expect(await check(200, #"{"tag_name":"v0.8.4"}"#) == .current)
        #expect(await check(404, #"{"message":"Not Found"}"#) == .failed)
        #expect(await check(403, #"{"tag_name":"v0.9.1"}"#) == .failed)
        #expect(await check(200, "<html>") == .failed)
        #expect(await check(200, #"{"tag_name":"nightly"}"#) == .failed)
        let offline = UpdateChecker(installed: "0.9.0") { _ in throw URLError(.notConnectedToInternet) }
        await offline.check()
        #expect(offline.state == .failed && offline.newer == nil)
    }

    @Test func asksWithoutSayingWhoIsAsking() throws {
        let request = UpdateChecker.request
        #expect(request.url?.host() == "api.github.com" && request.url?.query() == nil && request.httpBody == nil)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "Waft")
        #expect(request.value(forHTTPHeaderField: "Accept-Language") == "en")
    }

    @Test func neverChecksUnlessAskedTo() throws {
        let settings = try TemporarySettings(), defaults = settings.defaults
        defer { settings.remove() }
        #expect(!Preferences(defaults: defaults).checksForUpdates)
    }
}
