import Foundation

/// Keeps the power history on disk across restarts, in one small file.
///
/// Losing it costs a chart, so nothing here is allowed to matter to the rest of
/// the app: a file that cannot be read is an empty history, and one that cannot
/// be written is tried again at the next turn and otherwise ignored.
///
/// Call it from one thread. The writing itself happens on another.
public final class HistoryStore {
    /// Seconds between routine saves, and so the most a crash can lose.
    public static let interval: TimeInterval = 600
    /// How long sleep or quitting may be held up by a disk that does not answer.
    private static let patience: DispatchTimeInterval = .seconds(1)

    let file: URL
    private let queue = DispatchQueue(label: "WattDrop.history", qos: .utility)

    /// When the last routine save was tried, successful or not.
    private var lastTurn: TimeInterval?
    /// `PowerHistory.changeCount` as of the last save. A freshly loaded history
    /// starts at zero, and so does this.
    private var savedCount = 0
    /// Writes started, for the tests.
    private(set) var attempts = 0

    private let lock = NSLock()
    private var lastWriteFailed = false

    /// - Parameter directory: created on the first save. Defaults to
    ///   `~/Library/Application Support/WattDrop`.
    public init(directory: URL? = nil) {
        let folder = directory ?? URL.applicationSupportDirectory.appending(path: "WattDrop")
        file = folder.appending(path: "history.dat")
    }

    /// The saved history, minus whatever has gone stale. Never fails: a missing,
    /// damaged or foreign file gives an empty one.
    public func load(wallClock: Date = Date()) -> PowerHistory {
        savedCount = 0
        guard let handle = try? FileHandle(forReadingFrom: file) else { return PowerHistory() }
        defer { try? handle.close() }
        // One byte more than expected is enough to tell that it is not ours.
        guard let data = try? handle.read(upToCount: PowerHistory.archiveSize + 1) else {
            return PowerHistory()
        }
        return PowerHistory(archive: data, wallClock: wallClock) ?? PowerHistory()
    }

    /// Saves if the last turn was long enough ago and there is something new.
    /// Cheap enough to call after every reading; the write is not waited for.
    public func saveIfDue(_ history: PowerHistory, at monotonic: TimeInterval = PowerHistory.now) {
        guard let last = lastTurn, monotonic >= last else {
            lastTurn = monotonic        // the first turn comes an interval from now
            return
        }
        guard monotonic - last >= Self.interval, needsSaving(history) else { return }
        lastTurn = monotonic
        _ = write(history)
    }

    /// Saves anything new right away and waits for it, though not for long.
    /// For sleep and quitting.
    public func saveNow(_ history: PowerHistory) {
        guard needsSaving(history) else { return }
        _ = write(history)?.wait(timeout: .now() + Self.patience)
    }

    /// Lets a test see the result of a save that nobody waited for.
    func waitUntilIdle() { queue.sync {} }

    private func needsSaving(_ history: PowerHistory) -> Bool {
        history.changeCount != savedCount || lock.withLock { lastWriteFailed }
    }

    private func write(_ history: PowerHistory) -> DispatchWorkItem? {
        // Encoded here: handing the history itself to the other thread would
        // make the next reading copy every ring.
        guard let data = history.archive() else { return nil }
        savedCount = history.changeCount
        attempts += 1
        let item = DispatchWorkItem { [self] in
            let failed = !Self.replace(file, with: data)
            lock.withLock { lastWriteFailed = failed }
        }
        queue.async(execute: item)
        return item
    }

    /// Writes beside the file and renames over it, so that a crash leaves either
    /// the old one or the new one. Created private from the start: when someone
    /// was at their Mac is nobody else's business.
    private static func replace(_ file: URL, with data: Data) -> Bool {
        let folder = file.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        } catch { return false }

        let temporary = file.path + ".new"
        unlink(temporary)               // left behind by a crash
        let descriptor = open(temporary, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { return false }
        let written = data.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
        let closed = close(descriptor) == 0
        guard written == data.count, closed, rename(temporary, file.path) == 0 else {
            unlink(temporary)
            return false
        }
        return true
    }
}
