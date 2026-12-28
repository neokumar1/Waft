import Foundation
import Testing
@testable import FanControl
import WaftCore

/// A helper that lets itself be replaced has to be sure by what. This signs small programs with real certificates.
@Suite(.serialized) struct ReplacingTheHelper {
    /// Somebody with a certificate, in a keychain of their own.
    private struct Signer {
        let folder: URL
        var keychain: String { folder.appending(path: "test.keychain-db").path }

        init(in place: URL) throws {
            folder = place.appending(path: UUID().uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try ReplacingTheHelper.run("/usr/bin/security", "create-keychain", "-p", "test", keychain)
            try ReplacingTheHelper.run("/usr/bin/security", "unlock-keychain", "-p", "test", keychain)
            let project = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            try ReplacingTheHelper.run(project.appending(path: "scripts/certificate.sh").path, keychain)
            try ReplacingTheHelper.run("/usr/bin/security", "set-key-partition-list", "-S", "apple-tool:,apple:", "-s", "-k", "test", keychain)
        }

        func sign(_ program: URL, as name: String = HelperInfo.label) throws {
            // Before macOS 27, codesign only finds a certificate in a keychain that macOS searches by itself.
            if #unavailable(macOS 27) {
                let usual = try ReplacingTheHelper.run("/usr/bin/security", "list-keychains", "-d", "user").matches(of: /"(.+)"/).map { String($0.1) }
                try ReplacingTheHelper.run("/usr/bin/security", ["list-keychains", "-d", "user", "-s"] + usual + [keychain])
                defer { _ = try? ReplacingTheHelper.run("/usr/bin/security", ["list-keychains", "-d", "user", "-s"] + usual) }
                try signNow(program, as: name)
            } else {
                try signNow(program, as: name)
            }
        }

        private func signNow(_ program: URL, as name: String) throws {
            try ReplacingTheHelper.run("/usr/bin/codesign", "--force", "--timestamp=none", "--options", "runtime", "--identifier", name, "--keychain", keychain, "--sign", "Waft", program.path)
        }
    }

    @discardableResult private static func run(_ program: String, _ arguments: String...) throws -> String { try run(program, arguments) }
    @discardableResult private static func run(_ program: String, _ arguments: [String]) throws -> String {
        let process = Process(), output = Pipe()
        process.executableURL = URL(filePath: program)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = output
        try process.run()
        let said = String(decoding: try output.fileHandleForReading.readToEnd() ?? Data(), as: UTF8.self)
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "\(program) \(arguments.first ?? ""): \(said)")
        return said
    }

    private let place = FileManager.default.temporaryDirectory.appending(path: "waft-update-\(UUID().uuidString)")

    /// A program that knows its version, as the helper does.
    private func program(_ version: String) throws -> URL {
        let file = place.appending(path: UUID().uuidString), plist = file.appendingPathExtension("plist"), source = file.appendingPathExtension("c")
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleShortVersionString": version], format: .xml, options: 0).write(to: plist)
        try Data("int main(void) { return 0; }".utf8).write(to: source)
        try Self.run("/usr/bin/cc", source.path, "-o", file.path, "-Wl,-sectcreate,__TEXT,__info_plist,\(plist.path)")
        return file
    }

    @Test func onlyANewerOneFromTheSamePlaceGetsIn() throws {
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        defer { try? FileManager.default.removeItem(at: place) }
        let us = try Signer(in: place), others = try Signer(in: place)
        let old = try program("0.8.1"), now = try program("0.9.0"), next = try program("0.10.0")
        for file in [old, now, next] { try us.sign(file) }
        let folder = place.appending(path: "tools"), helper = folder.appending(path: HelperInfo.label)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        try FileManager.default.copyItem(at: now, to: helper)
        let requirement = try #require(CodeIdentity.sibling(HelperInfo.label, of: helper))
        #expect(requirement.wholeMatch(of: /identifier "dev.waft.helper" and certificate leaf = H"[0-9a-f]{40}"/) != nil)
        let update = HelperUpdate(place: helper, requirement: requirement, version: "0.9.0")
        func refuses(_ reason: HelperUpdate.Refusal, _ program: Data, _ note: Comment) throws {
            #expect(throws: reason, note) { try update.install(program) }
            #expect(try Data(contentsOf: helper) == Data(contentsOf: now), note)
            #expect(try FileManager.default.contentsOfDirectory(atPath: folder.path) == [HelperInfo.label], "nothing may be left behind")
        }

        try refuses(.notOurs, Data(), "nothing at all")
        try refuses(.notOurs, Data("#!/bin/sh\n".utf8), "a script")
        try refuses(.older, Data(contentsOf: old), "an old one, with every mistake it had")
        // The signature covers all of it.
        var changed = try Data(contentsOf: next)
        let word = try #require(changed.range(of: Data("0.10.0".utf8)))
        changed.replaceSubrange(word, with: Data("0.99.0".utf8))
        try refuses(.notOurs, changed, "changed after it was signed")
        try others.sign(next)
        #expect(CodeIdentity.sibling(HelperInfo.label, of: next) != requirement)
        try refuses(.notOurs, Data(contentsOf: next), "a certificate that only has the same name")
        try Self.run("/usr/bin/codesign", "--force", "--identifier", HelperInfo.label, "--sign", "-", next.path)
        try refuses(.notOurs, Data(contentsOf: next), "signed by nobody")
        try us.sign(next, as: "dev.waft.Waft")
        try refuses(.notOurs, Data(contentsOf: next), "another program of ours")

        try us.sign(next)
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: folder.path)
        try refuses(.unsafePlace, Data(contentsOf: next), "a folder where anyone could swap it")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)

        try update.install(Data(contentsOf: next))
        #expect(try Data(contentsOf: helper) == Data(contentsOf: next))
        #expect(CodeIdentity.version(of: helper) == "0.10.0")
        #expect(try FileManager.default.attributesOfItem(atPath: helper.path)[.posixPermissions] as? Int == 0o755)
        // The same version again is fine. It happens while working on Waft.
        try HelperUpdate(place: helper, requirement: requirement, version: "0.10.0").install(Data(contentsOf: next))

        // Signed a second time, the file is different and the program is the same.
        let hash = CodeIdentity.hash(of: next)
        try us.sign(next)
        #expect(hash != nil && CodeIdentity.hash(of: next) == hash)
        #expect(CodeIdentity.hash(of: now) != hash)
    }

    /// The helper refuses an older one, so its version has to go up together with Waft's.
    @Test func theHelperHasWaftsVersion() throws {
        let support = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appending(path: "Support")
        let versions = ["Info.plist", "Helper.plist"].map { NSDictionary(contentsOf: support.appending(path: $0))?["CFBundleShortVersionString"] as? String }
        #expect(versions[0] != nil && versions[0] == versions[1])
    }
}
