import AppKit
import CryptoKit
import Observation
import Security
import WaftCore

/// Installs the root helper as a launch daemon.
///
/// Apple's SMAppService needs a paid signing identity. Waft is ad-hoc signed, so it
/// asks for an administrator password once and installs the daemon itself. The
/// daemon only accepts connections from this exact build, identified by code hash.
@MainActor @Observable
final class HelperInstaller {
    enum State: Sendable { case unknown, missing, outdated, installed }

    struct Failure: Equatable {
        var message: String
        /// The install script's exit code, or AppleScript's error number.
        var code: Int
    }

    /// Exit codes of the install script, in words that are safe to put in a report.
    nonisolated static let changedDuringInstall = 3, didNotStart = 4, incompleteCopy = 5
    nonisolated static let reasons = [
        changedDuringInstall: "it changed while being installed", didNotStart: "macOS didn’t start it", incompleteCopy: "incomplete copy of Waft",
    ]

    private(set) var state = State.unknown
    private(set) var isWorking = false
    private(set) var failure: Failure?

    private var bundledHelper: URL {
        Bundle.main.bundleURL.appending(path: "Contents/Library/Helpers/WaftHelper")
    }

    func refresh() async {
        let bundled = bundledHelper
        state = await Task.detached { Self.check(bundled: bundled) }.value
    }

    private nonisolated static func check(bundled: URL) -> State {
        guard FileManager.default.fileExists(atPath: HelperInfo.binaryPath),
              let plist = NSDictionary(contentsOfFile: HelperInfo.plistPath),
              let arguments = plist["ProgramArguments"] as? [String]
        else { return .missing }
        guard let requirement = clientRequirement(), arguments.last == requirement,
              let installed = hash(of: URL(filePath: HelperInfo.binaryPath)), installed == hash(of: bundled)
        else { return .outdated }
        return .installed
    }

    func install() async {
        await perform {
            guard let requirement = Self.clientRequirement(), let hash = Self.hash(of: bundledHelper),
                  Self.isIntact(requirement: requirement) else {
                return Failure(message: "This copy of Waft is incomplete or was changed after it was built. Build or download it again.", code: Self.incompleteCopy)
            }
            return Self.runAsAdministrator(
                Self.installScript(helper: bundledHelper.path, hash: hash, requirement: requirement),
                prompt: "Waft needs an administrator’s permission to install the helper that changes fan speeds.")
        }
    }

    func remove() async {
        await perform {
            Self.runAsAdministrator(Self.removeScript, prompt: "Waft needs an administrator’s permission to remove its fan helper.")
        }
    }

    private func perform(_ action: () -> Failure?) async {
        isWorking = true
        failure = action()
        await refresh()
        isWorking = false
    }

    // MARK: - Identity

    /// "Exactly this build of Waft", as a code signing requirement.
    nonisolated static func clientRequirement() -> String? {
        var code: SecCode?
        var staticCode: SecStaticCode?
        var info: CFDictionary?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &staticCode) == errSecSuccess, let staticCode,
              SecCodeCopySigningInformation(staticCode, [], &info) == errSecSuccess,
              let hash = (info as? [CFString: Any])?[kSecCodeInfoUnique] as? Data
        else { return nil }
        return "cdhash H\"\(hash.map { String(format: "%02x", $0) }.joined())\""
    }

    /// Whether the files on disk, helper included, are still the ones this running app was signed with.
    private nonisolated static func isIntact(requirement text: String) -> Bool {
        var code: SecStaticCode?
        var requirement: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
        guard SecStaticCodeCreateWithPath(Bundle.main.bundleURL as CFURL, [], &code) == errSecSuccess, let code,
              SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess
        else { return false }
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    private nonisolated static func hash(of url: URL) -> String? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - Scripts

    private static func quote(_ text: String) -> String {
        "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    static func installScript(helper: String, hash: String, requirement: String) -> String {
        let plist: [String: Any] = [
            "Label": HelperInfo.label,
            "ProgramArguments": [HelperInfo.binaryPath, "--client", requirement],
            "MachServices": [HelperInfo.label: true],
            // Restart after a crash, so fans are always given back.
            "KeepAlive": ["SuccessfulExit": false],
            "ProcessType": "Background",
        ]
        let data = (try? PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)) ?? Data()
        // The helper is copied into a folder only root can touch before its hash is
        // checked, so it can't be swapped between the check and the install.
        return """
        set -e
        umask 022
        work=$(/usr/bin/mktemp -d /private/var/root/waft.XXXXXX)
        trap '/bin/rm -rf "$work"' EXIT
        /bin/cp -X \(quote(helper)) "$work/helper"
        actual=$(/usr/bin/shasum -a 256 "$work/helper" | /usr/bin/cut -d ' ' -f 1)
        [ "$actual" = \(quote(hash)) ] || { echo 'The helper changed while it was being installed.' >&2; exit \(changedDuringInstall); }
        echo \(quote(data.base64EncodedString())) | /usr/bin/base64 -D > "$work/plist"
        /bin/launchctl bootout system/\(HelperInfo.label) 2>/dev/null || true
        # When replacing a helper, have the new one start by giving every fan back.
        [ ! -e \(quote(HelperInfo.binaryPath)) ] || /usr/bin/touch /var/run/dev.waft.helper.active
        /bin/mkdir -p /Library/PrivilegedHelperTools
        /usr/bin/install -o root -g wheel -m 755 "$work/helper" \(quote(HelperInfo.binaryPath))
        /usr/bin/install -o root -g wheel -m 644 "$work/plist" \(quote(HelperInfo.plistPath))
        for attempt in 1 2 3 4 5 6; do
          /bin/launchctl bootstrap system \(quote(HelperInfo.plistPath)) 2>/dev/null && exit 0
          /bin/sleep 0.5
        done
        echo 'macOS did not start the helper.' >&2
        exit \(didNotStart)
        """
    }

    static let removeScript = """
    /bin/launchctl bootout system/\(HelperInfo.label) 2>/dev/null || true
    /bin/rm -f \(quote(HelperInfo.binaryPath)) \(quote(HelperInfo.plistPath)) /var/run/dev.waft.helper.active
    """

    /// Returns nil on success. Cancelling isn't a failure.
    private static func runAsAdministrator(_ script: String, prompt: String) -> Failure? {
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
