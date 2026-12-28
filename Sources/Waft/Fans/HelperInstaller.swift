import AppKit
import Observation
import WaftCore

/// Installs the root helper as a launch daemon.
///
/// Apple's SMAppService needs a paid signing identity, which Waft doesn't have. So it asks for an
/// administrator's password once and installs the daemon itself. From then on, the daemon only listens to
/// apps signed with the same certificate, and lets them replace it. A Waft that somebody built without a
/// certificate is recognised by its code hash instead, and has to ask again after every change.
@MainActor @Observable
final class HelperInstaller {
    enum State: String, Codable, Sendable { case unknown, missing, outdated, installed }

    struct Failure: Equatable {
        var message: String
        /// The install script's exit code, or AppleScript's error number.
        var code: Int
    }

    /// Exit codes of the install script, in words that are safe to put in a report.
    nonisolated static let changedDuringInstall = 3, didNotStart = 4, incompleteCopy = 5
    nonisolated static let reasons = [
        changedDuringInstall: "it changed while being installed", didNotStart: "macOS didn’t start it", incompleteCopy: "incomplete or replaced copy of Waft",
    ]

    private(set) var state: State
    private(set) var isWorking = false
    private(set) var failure: Failure?

    /// Tests say how it is, instead of looking at the Mac they run on.
    private let isPretend: Bool

    init(state: State? = nil) { (self.state, isPretend) = (state ?? .unknown, state != nil) }

    private static let helperPath = "Contents/Library/Helpers/WaftHelper"
    private var bundledHelper: URL { Bundle.main.bundleURL.appending(path: Self.helperPath) }

    func refresh() async {
        guard !isPretend else { return }
        let bundled = bundledHelper
        // Pictures of the welcome show it as it is on a new Mac.
        state = DebugState.shows("welcome") ? .missing : await Task.detached { Self.check(bundled: bundled) }.value
    }

    private nonisolated static func check(bundled: URL) -> State {
        guard FileManager.default.fileExists(atPath: HelperInfo.binaryPath), let trusted = trustedApp() else { return .missing }
        guard trusted == CodeIdentity.thisProgram(), let installed = CodeIdentity.hash(of: URL(filePath: HelperInfo.binaryPath)),
              installed == CodeIdentity.hash(of: bundled) else { return .outdated }
        return .installed
    }

    /// Who the installed helper listens to.
    private nonisolated static func trustedApp() -> String? {
        (NSDictionary(contentsOfFile: HelperInfo.plistPath)?["ProgramArguments"] as? [String])?.last
    }

    /// After an update of Waft, hands the new helper to the one that's installed. If that one doesn't know this
    /// Waft, or refuses, everything stays as it is and an administrator has to allow it.
    func update(through client: any FanHelper) async {
        guard state == .outdated, isPretend || Self.trustedApp() == CodeIdentity.thisProgram(),
              let program = isPretend ? Data() : try? Data(contentsOf: bundledHelper), await client.update(to: program) else { return }
        if isPretend { state = .installed } else { await refresh() }
    }

    func install() async {
        await perform {
            // The script checks again, but this way nobody types a password for nothing.
            guard let build = CodeIdentity.thisBuild(), let program = CodeIdentity.thisProgram(), CodeIdentity.check(Bundle.main.bundleURL, is: build) else {
                return Failure(message: "This copy of Waft is incomplete, or was replaced while it was open. Quit Waft and open it again. If that doesn’t help, download it again.", code: Self.incompleteCopy)
            }
            return Self.runAsAdministrator(
                Self.installScript(app: Bundle.main.bundlePath, build: build, trusting: program),
                prompt: "Waft needs an administrator’s permission to install its fan helper.")
        }
    }

    /// - Parameter goodbye: Finishes whatever the helper is doing, while nobody can ask it for more.
    func remove(after goodbye: () async -> Void) async {
        await perform(after: goodbye) {
            Self.runAsAdministrator(Self.removeScript, prompt: "Waft needs an administrator’s permission to remove its fan helper.")
        }
    }

    func forgetFailure() { failure = nil }

    private func perform(after preparation: () async -> Void = {}, _ action: () -> Failure?) async {
        guard !isWorking else { return }
        isWorking = true
        failure = nil
        await preparation()
        // Waft stands still while macOS asks for the password, so let the sheet close and the buttons turn grey first.
        try? await Task.sleep(for: .milliseconds(350))
        failure = action()
        await refresh()
        isWorking = false
    }

    // MARK: - Scripts

    private static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Copies Waft into a folder, and makes sure that the copy is the build that's running, helper included.
    ///
    /// Only the copy is checked, and only the copy is used. In a folder nobody else can
    /// write to, nothing can be swapped in between.
    static func copyScript(app: String, build: String) -> String {
        """
        /bin/cp -RX \(quote(app)) "$work/Waft.app"
        /usr/bin/codesign --verify --strict --deep -R=\(quote(build)) "$work/Waft.app" 2>/dev/null || {
          echo 'Waft changed while its helper was being installed.' >&2
          exit \(changedDuringInstall)
        }
        """
    }

    /// - Parameter program: What the helper listens to from now on, as a code signing requirement.
    static func installScript(app: String, build: String, trusting program: String) -> String {
        let plist: [String: Any] = [
            "Label": HelperInfo.label,
            "ProgramArguments": [HelperInfo.binaryPath, "--client", program],
            "MachServices": [HelperInfo.label: true],
            // Restart after a crash, so fans are always given back.
            "KeepAlive": ["SuccessfulExit": false],
            "ProcessType": "Background",
        ]
        let data = (try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)) ?? Data()
        return """
        set -e
        umask 022
        work=$(/usr/bin/mktemp -d /private/var/root/waft.XXXXXX)
        trap '/bin/rm -rf "$work"' EXIT
        \(copyScript(app: app, build: build))
        echo \(quote(data.base64EncodedString())) | /usr/bin/base64 -D > "$work/plist"
        /bin/launchctl bootout system/\(HelperInfo.label) 2>/dev/null || true
        # When replacing a helper, have the new one start by giving every fan back.
        [ ! -e \(quote(HelperInfo.binaryPath)) ] || /usr/bin/touch /var/run/dev.waft.helper.active
        /bin/mkdir -p /Library/PrivilegedHelperTools
        /usr/bin/install -o root -g wheel -m 755 "$work/Waft.app/\(helperPath)" \(quote(HelperInfo.binaryPath))
        /usr/bin/install -o root -g wheel -m 644 "$work/plist" \(quote(HelperInfo.plistPath))
        for attempt in 1 2 3 4 5 6; do
          /bin/launchctl bootstrap system \(quote(HelperInfo.plistPath)) 2>/dev/null && exit 0
          /bin/sleep 0.5
        done
        # Files without a running helper would look like a finished installation.
        /bin/rm -f \(quote(HelperInfo.binaryPath)) \(quote(HelperInfo.plistPath))
        echo 'macOS did not start the helper. Make sure it’s allowed in System Settings > General > Login Items & Extensions, then try again.' >&2
        exit \(didNotStart)
        """
    }

    static let removeScript = """
    /bin/launchctl bootout system/\(HelperInfo.label) 2>/dev/null || true
    /bin/rm -f \(quote(HelperInfo.binaryPath)) \(quote(HelperInfo.plistPath)) /var/run/dev.waft.helper.active
    """

    /// Forgets the variables Waft was started with. A shell takes over functions from them, so
    /// whoever started Waft could otherwise replace a command in a script that runs as root.
    static func cleanEnvironment() {
        let needed: Set = ["HOME", "USER", "LOGNAME", "TMPDIR", "__CF_USER_TEXT_ENCODING"]
        for name in ProcessInfo.processInfo.environment.keys where !needed.contains(name) { unsetenv(name) }
    }

    /// Returns nil on success. Cancelling isn't a failure.
    private static func runAsAdministrator(_ script: String, prompt: String) -> Failure? {
        cleanEnvironment()
        func literal(_ text: String) -> String {
            "\"" + text.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
        }
        let source = "do shell script \(literal(script)) with prompt \(literal(prompt)) with administrator privileges"
        var error: NSDictionary?
        NSAppleScript(source: source)?.executeAndReturnError(&error)
        guard let error else { return nil }
        let code = error[NSAppleScript.errorNumber] as? Int ?? 0
        if code == -128 { return nil }
        return Failure(message: error[NSAppleScript.errorMessage] as? String ?? "The helper couldn’t be installed.", code: code)
    }
}
