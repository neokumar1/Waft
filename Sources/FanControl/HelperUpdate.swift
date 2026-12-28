import Foundation
import WaftCore

/// Puts another version of the helper in the place of the one that's running, without asking anybody.
///
/// An administrator allowed Waft's helper once. Another version of it is let in only if it's signed with the
/// same certificate and isn't older, so that nobody can bring back a mistake that was fixed.
public struct HelperUpdate {
    public enum Refusal: Error, Equatable { case unsafePlace, notWritten, notOurs, older }

    private let place: URL
    /// What the other version has to be, as a code signing requirement.
    private let requirement: String
    private let version: String

    public init(place: URL, requirement: String, version: String) {
        (self.place, self.requirement, self.version) = (place, requirement, version)
    }

    /// Only a copy that nobody else can write to is checked, and only that copy is used.
    public func install(_ program: Data) throws(Refusal) {
        var folder = stat()
        guard lstat(place.deletingLastPathComponent().path, &folder) == 0, folder.st_mode & S_IFMT == S_IFDIR,
              folder.st_uid == geteuid(), folder.st_mode & 0o022 == 0 else { throw .unsafePlace }
        let copy = place.appendingPathExtension("new")
        unlink(copy.path)
        defer { unlink(copy.path) }
        let file = open(copy.path, O_CREAT | O_EXCL | O_WRONLY | O_NOFOLLOW, 0o700)
        guard file >= 0 else { throw .notWritten }
        let handle = FileHandle(fileDescriptor: file, closeOnDealloc: true)
        guard (try? handle.write(contentsOf: program)) != nil, fchmod(file, 0o755) == 0, (try? handle.synchronize()) != nil,
              (try? handle.close()) != nil else { throw .notWritten }
        guard CodeIdentity.check(copy, is: requirement) else { throw .notOurs }
        guard let new = CodeIdentity.version(of: copy), new.compare(version, options: .numeric) != .orderedAscending else { throw .older }
        guard rename(copy.path, place.path) == 0 else { throw .notWritten }
    }
}
