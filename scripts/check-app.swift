// Starts Waft the way people do, and checks that it opens, gives its memory back and quits, all without a crash.
// Takes about a minute:
//
//     CONFIG=debug scripts/bundle.sh && swift scripts/check-app.swift build/Waft.app [folder for pictures]
//
// Only a debug build can close its window by itself (see DebugState) and keeps settings of its own. Of any other,
// this checks just the opening and quitting.

import AppKit

setvbuf(stdout, nil, _IOLBF, 0)
let arguments = CommandLine.arguments
guard arguments.count > 1, let bundle = Bundle(path: arguments[1]), let id = bundle.bundleIdentifier else {
    print("Usage: swift scripts/check-app.swift <Waft.app> [folder for pictures]")
    exit(2)
}
let isDebug = id.hasSuffix(".debug"), started = Date.now

func copies() -> [NSRunningApplication] { NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { !$0.isTerminated } }

func fail(_ reason: String) -> Never {
    print("✘ \(reason)")
    copies().forEach { $0.forceTerminate() }
    exit(1)
}

/// Waits until something is there, and says how long that took.
@discardableResult func wait<Value>(for what: String, limit: Double = 60, _ look: () -> Value?) -> Value {
    let start = Date.now
    while Date.now.timeIntervalSince(start) < limit {
        if let value = look() {
            print("✔ \(what), after \(String(format: "%.1f", Date.now.timeIntervalSince(start))) s")
            return value
        }
        RunLoop.main.run(until: .now + 0.1)
    }
    fail("\(what): not within \(Int(limit)) s")
}

func open(new: Bool) {
    let configuration = NSWorkspace.OpenConfiguration()
    configuration.createsNewApplicationInstance = new
    if new, isDebug { configuration.environment = ["WAFT_SHOW": "real,closes,soon"] }
    NSWorkspace.shared.openApplication(at: bundle.bundleURL, configuration: configuration) { _, error in
        if let error { print("macOS says: \(error.localizedDescription)") }
    }
}

func window(of app: NSRunningApplication) -> CGWindowID? {
    let all = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[CFString: Any]] ?? []
    return all.first { window in
        let bounds = (window[kCGWindowBounds] as? NSDictionary).flatMap { CGRect(dictionaryRepresentation: $0) } ?? .zero
        return window[kCGWindowOwnerPID] as? pid_t == app.processIdentifier && window[kCGWindowLayer] as? Int == 0 && bounds.width >= 800
    }?[kCGWindowNumber] as? CGWindowID
}

func megabytes(_ app: NSRunningApplication) -> Int {
    var usage = rusage_info_v4()
    _ = withUnsafeMutablePointer(to: &usage) { $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(app.processIdentifier, RUSAGE_INFO_V4, $0) } }
    return Int(usage.ri_phys_footprint / 1_048_576)
}

/// Long enough for the Mac to be there and for anything that goes wrong soon after.
func stay(_ app: NSRunningApplication, seconds: Double, picture name: String) {
    RunLoop.main.run(until: .now + seconds)
    guard !app.isTerminated, let window = window(of: app) else { fail("Waft or its window is gone") }
    print("✔ It stays open")
    guard arguments.count > 2 else { return }
    try? FileManager.default.createDirectory(atPath: arguments[2], withIntermediateDirectories: true)
    let camera = Process()
    camera.executableURL = URL(filePath: "/usr/sbin/screencapture")
    camera.arguments = ["-x", "-o", "-l", "\(window)", "\(arguments[2])/\(name).png"]
    try? camera.run()
    camera.waitUntilExit()
}

guard copies().isEmpty else {
    print("✘ Quit the copy of Waft that's running first.")
    exit(1)
}
open(new: true)
var app = wait(for: "Waft starts") { copies().first }
RunLoop.main.run(until: .now + 2)
// Someone new gets the window at once. Everyone else has Waft in the menu bar, and opens it again.
if window(of: app) == nil { open(new: false) }
wait(for: "Its window opens") { window(of: app) }
if isDebug {
    var most = 0
    wait(for: "The window closes") {
        most = max(most, megabytes(app))
        return window(of: app) == nil ? true : nil
    }
    let first = app.processIdentifier
    app = wait(for: "A fresh copy takes over") { copies().count == 1 ? copies().first { $0.processIdentifier != first } : nil }
    // It got the same words, so for its first six seconds it would close its window, too.
    RunLoop.main.run(until: .now + 8)
    guard !app.isTerminated else { fail("The fresh copy is gone") }
    let now = megabytes(app)
    // A virtual Mac, such as GitHub's, can't draw in 3D, so there the first one is small, too.
    guard now < 80 else { fail("It uses \(now) MB, and the one before it used up to \(most) MB") }
    print("✔ It uses \(now) MB, and the one before it used up to \(most) MB")
    open(new: false)
    wait(for: "The window opens again") { window(of: app) }
}
stay(app, seconds: 10, picture: isDebug ? "debug" : "release")
app.terminate()
wait(for: "Waft quits", limit: 15) { copies().isEmpty ? true : nil }

// macOS takes a while to write them.
RunLoop.main.run(until: .now + 10)
let folder = URL.libraryDirectory.appending(path: "Logs/DiagnosticReports")
let reports = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
let crashes = reports.filter { report in
    report.lastPathComponent.hasPrefix("Waft-") && ((try? report.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast) > started
}
guard crashes.isEmpty else { fail("Waft crashed: \(crashes.map(\.lastPathComponent).joined(separator: ", "))") }
print("✔ No crash")
