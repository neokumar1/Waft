import Foundation
import Security
import Testing
import WaftCore
@testable import Waft

/// The parts of installing the root helper that decide what to trust. None of these need an administrator.
@MainActor @Suite(.serialized) struct Installer {
    /// A small app with a helper inside, signed the way scripts/bundle.sh signs Waft.
    @MainActor private struct SampleApp {
        let folder = FileManager.default.temporaryDirectory.appending(path: "waft installer's \(UUID().uuidString)")
        var app: URL { folder.appending(path: "It's \"Waft\".app") }
        var helper: URL { app.appending(path: "Contents/Library/Helpers/WaftHelper") }

        init() async throws {
            for path in ["Contents/MacOS", "Contents/Library/Helpers"] {
                try FileManager.default.createDirectory(at: app.appending(path: path), withIntermediateDirectories: true)
            }
            try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "Waft", "CFBundleIdentifier": "dev.waft.sample"], format: .xml, options: 0)
                .write(to: app.appending(path: "Contents/Info.plist"))
            // For Apple silicon only, as Waft is. A universal program has one identity for each kind of chip.
            #expect(try await Installer.run("/usr/bin/lipo", ["/usr/bin/true", "-thin", "arm64e", "-output", app.appending(path: "Contents/MacOS/Waft").path]) == 0)
            try await replaceHelper(with: "/usr/bin/true")
            try await sign()
        }

        func replaceHelper(with program: String) async throws {
            try? FileManager.default.removeItem(at: helper)
            try FileManager.default.copyItem(at: URL(filePath: program), to: helper)
            try await Installer.run("/usr/bin/codesign", ["--force", "--identifier", "dev.waft.helper", "--sign", "-", helper.path])
        }

        func sign() async throws { try await Installer.run("/usr/bin/codesign", ["--force", "--sign", "-", app.path]) }

        func identity() throws -> String {
            var code: SecStaticCode?, info: CFDictionary?
            SecStaticCodeCreateWithPath(app as CFURL, [], &code)
            SecCodeCopySigningInformation(try #require(code), [], &info)
            let hash = try #require((info as? [CFString: Any])?[kSecCodeInfoUnique] as? Data)
            return "cdhash H\"\(hash.map { String(format: "%02x", $0) }.joined())\""
        }

        /// Runs the part of the install script that copies and checks. Zero if it would go on to install the helper.
        func copy(trusting requirement: String) async throws -> Int32 {
            let work = folder.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
            return try await Installer.run("/bin/sh", ["-c", "set -e; work=$1\n" + HelperInstaller.copyScript(app: app.path, build: requirement), "sh", work.path])
        }

        func remove() { try? FileManager.default.removeItem(at: folder) }
    }

    /// `Process.waitUntilExit` would run the main loop and then stop it, and the tests with it.
    @discardableResult
    private static func run(_ program: String, _ arguments: [String], output: Pipe? = nil) async throws -> Int32 {
        let process = Process()
        process.executableURL = URL(filePath: program)
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        if let output { process.standardOutput = output }
        return try await withCheckedThrowingContinuation { done in
            process.terminationHandler = { done.resume(returning: $0.terminationStatus) }
            do { try process.run() } catch { done.resume(throwing: error) }
        }
    }

    @Test func theHelperIsInstalledOnlyFromTheBuildThatAsksForIt() async throws {
        let sample = try await SampleApp()
        defer { sample.remove() }
        let ours = try sample.identity()
        #expect(try await sample.copy(trusting: ours) == 0)

        // Somebody swaps the helper and leaves the rest alone.
        try await sample.replaceHelper(with: "/usr/bin/false")
        #expect(try await sample.copy(trusting: ours) == Int32(HelperInstaller.changedDuringInstall))
        // Then signs the app again, so that everything in it fits together.
        try await sample.sign()
        #expect(try sample.identity() != ours)
        #expect(try await sample.copy(trusting: ours) == Int32(HelperInstaller.changedDuringInstall))
        // Or adds something to it.
        try await sample.replaceHelper(with: "/usr/bin/true")
        try await sample.sign()
        let again = try sample.identity()
        #expect(try await sample.copy(trusting: again) == 0)
        try Data("extra".utf8).write(to: sample.app.appending(path: "Contents/Library/extra"))
        #expect(try await sample.copy(trusting: again) == Int32(HelperInstaller.changedDuringInstall))
    }

    /// The whole script, with every place that belongs to root moved to a temporary folder.
    @Test func theScriptPutsEverythingInPlace() async throws {
        let sample = try await SampleApp()
        defer { sample.remove() }
        let root = FileManager.default.temporaryDirectory.appending(path: "waft-root-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for folder in ["Library/LaunchDaemons", "run", "home"] {
            try FileManager.default.createDirectory(at: root.appending(path: folder), withIntermediateDirectories: true)
        }
        // Notes what it was asked to do, and fails the first time, as launchd does while an old helper is still leaving.
        let stub = "#!/bin/sh\necho \"$1 $2\" >> '\(root.path)/calls'\n[ \"$1\" = bootout ] || [ -e '\(root.path)/tried' ] || { touch '\(root.path)/tried'; exit 5; }\n"
        try Data(stub.utf8).write(to: root.appending(path: "launchctl"))
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: root.appending(path: "launchctl").path)

        func install() async throws -> Int32 {
            let script = HelperInstaller.installScript(app: sample.app.path, build: try sample.identity(), trusting: "identifier \"dev.waft.sample\"")
                .replacing("/private/var/root/", with: "\(root.path)/home/").replacing("-o root -g wheel ", with: "")
                .replacing("'/Library/", with: "'\(root.path)/Library/").replacing("-p /Library/", with: "-p \(root.path)/Library/")
                .replacing("/var/run/", with: "\(root.path)/run/").replacing("/bin/launchctl", with: "\(root.path)/launchctl")
            return try await Self.run("/bin/sh", ["-c", script])
        }
        func file(_ path: String) -> URL { root.appending(path: path) }

        #expect(try await install() == 0)
        #expect(try Data(contentsOf: file("Library/PrivilegedHelperTools/dev.waft.helper")) == Data(contentsOf: sample.helper))
        let plist = try #require(NSDictionary(contentsOf: file("Library/LaunchDaemons/dev.waft.helper.plist")))
        #expect(plist["ProgramArguments"] as? [String] == [HelperInfo.binaryPath, "--client", "identifier \"dev.waft.sample\""])
        #expect(try String(contentsOf: file("calls"), encoding: .utf8) == "bootout system/dev.waft.helper\nbootstrap system\nbootstrap system\n")
        #expect(!FileManager.default.fileExists(atPath: file("run/dev.waft.helper.active").path), "a first helper has nothing to give back")
        // The next one starts by giving the fans back, whatever the old one was doing.
        #expect(try await install() == 0)
        #expect(FileManager.default.fileExists(atPath: file("run/dev.waft.helper.active").path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: file("home").path).isEmpty, "nothing should be left behind")

        // If macOS refuses to start it, its files would only make Waft think that all is well.
        try Data("#!/bin/sh\n[ \"$1\" = bootout ]\n".utf8).write(to: file("launchctl"))
        #expect(try await install() == Int32(HelperInstaller.didNotStart))
        for path in ["Library/PrivilegedHelperTools/dev.waft.helper", "Library/LaunchDaemons/dev.waft.helper.plist"] {
            #expect(!FileManager.default.fileExists(atPath: file(path).path))
        }
        #expect(FileManager.default.fileExists(atPath: file("run/dev.waft.helper.active").path), "the next helper still has fans to give back")
    }

    /// Bash turns some variables into functions. This one would make every comparison in a script succeed.
    @Test func whoeverStartsWaftCannotChangeWhatItsScriptsDo() async throws {
        let before = ProcessInfo.processInfo.environment
        defer { for (name, value) in before { setenv(name, value, 1) } }
        func answer() async throws -> String {
            let output = Pipe()
            try await Self.run("/bin/sh", ["-c", "if [ a = b ]; then echo fooled; else echo fine; fi"], output: output)
            return String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        }
        setenv("BASH_FUNC_[%%", "() { return 0; }", 1)
        #expect(try await answer() == "fooled\n", "if macOS stops this by itself, the rest of this test proves nothing")
        HelperInstaller.cleanEnvironment()
        #expect(try await answer() == "fine\n")
        #expect(ProcessInfo.processInfo.environment["HOME"] == before["HOME"])
    }

    @Test func aRunningProgramKnowsWhichBuildItIs() throws {
        let requirement = try #require(CodeIdentity.thisBuild())
        #expect(requirement.wholeMatch(of: /cdhash H"[0-9a-f]{40}"/) != nil)
        // Who signed the program that runs the tests depends on the tools. It always has to recognise itself.
        #expect(CodeIdentity.thisProgram() != nil)
        // What launchd passes on to the helper has to survive the trip through the script.
        let script = HelperInstaller.installScript(app: "/Applications/Waft.app", build: requirement, trusting: requirement)
        let encoded = try #require(script.firstMatch(of: /echo '([A-Za-z0-9+\/=]+)' \| \/usr\/bin\/base64/)?.1)
        let plist = try PropertyListSerialization.propertyList(from: #require(Data(base64Encoded: String(encoded))), format: nil) as? [String: Any]
        #expect((plist?["ProgramArguments"] as? [String])?.suffix(2) == ["--client", requirement])
    }
}
