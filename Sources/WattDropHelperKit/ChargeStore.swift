import Foundation
import WattDropKit

/// What has to outlive the helper: how to put things back, and what was asked.
public struct ChargeRecord: Codable, Equatable, Sendable {
    /// The limit in force before the helper's first change.
    public let original: Int
    public var settings: ChargeSettings?
    /// With a range: on the way up to the limit, after falling below its lower end.
    public var isFilling = false
    public var fullOnce = false
    /// Another program set a limit of its own, which stays until asked again.
    public var hasYielded = false
    public var lastCalibration: Date?

    public init(original: Int, settings: ChargeSettings? = nil) {
        self.original = original
        self.settings = settings
    }
}

public protocol ChargeStoring: AnyObject {
    /// Nil when there is none, or none that can be trusted.
    func load() -> ChargeRecord?
    func save(_ record: ChargeRecord) throws
    /// True when there is no record left.
    func remove() -> Bool
}

/// One small file in a folder only its owner can enter. Every step goes through
/// the open folder and refuses links, so that nothing the file could be swapped
/// for is followed.
public final class ChargeStore: ChargeStoring {
    public static let folder = "/Library/Application Support/WattDrop"
    static let name = "charge.json"
    private static let temporary = "charge.json.new"
    private static let largest = 16 * 1024

    private let folder: String

    public init(folder: String = ChargeStore.folder) { self.folder = folder }

    public func load() -> ChargeRecord? {
        guard let directory = openFolder(creating: false) else { return nil }
        defer { close(directory) }
        let file = openat(directory, Self.name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard file >= 0 else { return nil }
        defer { close(file) }
        var info = stat()
        guard fstat(file, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == geteuid(),
              info.st_mode & 0o022 == 0, (1...off_t(Self.largest)).contains(info.st_size)
        else { return nil }
        var data = Data(count: Int(info.st_size))
        let count = data.withUnsafeMutableBytes { Darwin.read(file, $0.baseAddress, $0.count) }
        // The settings check themselves while being decoded.
        guard count == data.count, let record = try? JSONDecoder().decode(ChargeRecord.self, from: data),
              ChargeSettings.limits.contains(record.original) else { return nil }
        return record
    }

    /// Written beside the old file and renamed over it: a crash leaves one of
    /// the two, whole.
    public func save(_ record: ChargeRecord) throws {
        guard let data = try? JSONEncoder().encode(record),
              let directory = openFolder(creating: true) else { throw ChargeError.noRecord }
        defer { close(directory) }
        unlinkat(directory, Self.temporary, 0)          // left behind by a crash
        let file = openat(directory, Self.temporary, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard file >= 0 else { throw ChargeError.noRecord }
        let written = data.withUnsafeBytes { Darwin.write(file, $0.baseAddress, $0.count) }
        let flushed = fsync(file) == 0
        let closed = close(file) == 0
        guard written == data.count, flushed, closed,
              renameat(directory, Self.temporary, directory, Self.name) == 0
        else {
            unlinkat(directory, Self.temporary, 0)
            throw ChargeError.noRecord
        }
    }

    public func remove() -> Bool {
        guard let directory = openFolder(creating: false) else { return access(folder, F_OK) != 0 }
        defer { close(directory) }
        return unlinkat(directory, Self.name, 0) == 0 || errno == ENOENT
    }

    /// Nil unless it is a real folder that belongs to this user, which is root
    /// everywhere but in the tests.
    private func openFolder(creating: Bool) -> Int32? {
        if creating { mkdir(folder, 0o700) }
        let directory = open(folder, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directory >= 0 else { return nil }
        var info = stat()
        guard fstat(directory, &info) == 0, info.st_uid == geteuid(),
              info.st_mode & 0o077 == 0 || fchmod(directory, 0o700) == 0
        else {
            close(directory)
            return nil
        }
        return directory
    }
}
