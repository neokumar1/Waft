import CryptoKit
import Foundation
import Security

/// Who signed a program and which build it is, in the words macOS uses to check it.
///
/// Waft signs itself with a certificate of its own. Nobody vouches for that certificate, so macOS
/// still warns before the first start, but it's enough to recognise the next version by.
public enum CodeIdentity {
    /// "Exactly this build", by code hash. Nil if the program was replaced while it was running,
    /// because the file on disk then speaks for another build.
    public static func thisBuild() -> String? {
        guard let own = own(), let hash = own.info[kSecCodeInfoUnique] as? Data else { return nil }
        return confirmed("cdhash H\"\(hex(hash))\"", by: own.code)
    }

    /// "Any version of this program from whoever signed this one", or exactly this build if nobody signed it.
    public static func thisProgram() -> String? {
        guard let own = own(), let name = own.info[kSecCodeInfoIdentifier] as? String, let text = sameSigner(name, own.info) else { return thisBuild() }
        return confirmed(text, by: own.code) ?? thisBuild()
    }

    /// "The program with this name from whoever signed this one", or that one. Nil if nobody did.
    public static func sibling(_ name: String, of program: URL? = nil) -> String? {
        let signed = if let program { code(at: program).map(info) } else { own()?.info }
        return signed.flatMap { sameSigner(name, $0) }
    }

    /// Whether a program or an app on disk is complete, unchanged and what's described.
    public static func check(_ url: URL, is text: String) -> Bool {
        var requirement: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures)
        guard let code = code(at: url), SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else { return false }
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }

    /// The same for two copies of a build, even if they were signed at different times.
    public static func hash(of url: URL) -> Data? { code(at: url).flatMap { info($0)[kSecCodeInfoUnique] as? Data } }

    /// Part of what's signed, so nobody else can change it.
    public static func version(of url: URL) -> String? {
        (code(at: url).flatMap { info($0)[kSecCodeInfoPList] as? [String: Any] })?["CFBundleShortVersionString"] as? String
    }

    private static func own() -> (code: SecCode, info: [CFString: Any])? {
        var code: SecCode?, onDisk: SecStaticCode?
        guard SecCodeCopySelf([], &code) == errSecSuccess, let code,
              SecCodeCopyStaticCode(code, [], &onDisk) == errSecSuccess, let onDisk else { return nil }
        return (code, info(onDisk))
    }

    private static func code(at url: URL) -> SecStaticCode? {
        var code: SecStaticCode?
        return SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess ? code : nil
    }

    private static func info(_ code: SecStaticCode) -> [CFString: Any] {
        var info: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        return info as? [CFString: Any] ?? [:]
    }

    private static func sameSigner(_ name: String, _ info: [CFString: Any]) -> String? {
        // Apple renews its certificates, and the team stays the same.
        if let team = info[kSecCodeInfoTeamIdentifier] as? String {
            return "anchor apple generic and identifier \"\(name)\" and certificate leaf[subject.OU] = \"\(team)\""
        }
        // Requirements name a certificate by its SHA-1. That's macOS's choice, not Waft's.
        guard let certificate = (info[kSecCodeInfoCertificates] as? [SecCertificate])?.first else { return nil }
        return "identifier \"\(name)\" and certificate leaf = H\"\(hex(Data(Insecure.SHA1.hash(data: SecCertificateCopyData(certificate) as Data))))\""
    }

    /// The running program itself has the last word.
    private static func confirmed(_ text: String, by code: SecCode) -> String? {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess,
              SecCodeCheckValidity(code, [], requirement) == errSecSuccess else { return nil }
        return text
    }

    private static func hex(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }
}
