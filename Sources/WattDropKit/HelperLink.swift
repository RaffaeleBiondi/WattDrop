import Foundation

/// Calls to the helper that always come to an end.
///
/// XPC promises a reply or an error for each message, but not that a helper
/// which is alive and stuck will ever do either. So each call takes the first
/// of a reply, an error and a deadline, and ignores what comes after.
public final class HelperLink: @unchecked Sendable {
    public enum Failure: LocalizedError, Equatable {
        case unreachable, timedOut, unreadable
        /// The helper's own words.
        case refused(String)

        public var errorDescription: String? {
            switch self {
            case .unreachable: return "The WattDrop helper is not answering."
            case .timedOut: return "The WattDrop helper took too long to answer."
            case .unreadable: return "The WattDrop helper's answer could not be read."
            case .refused(let reason): return reason
            }
        }
    }

    private let connect: () -> NSXPCConnection
    private let lock = NSLock()
    private var connection: NSXPCConnection?

    /// `connect` makes a connection that has not been started.
    public init(connect: @escaping () -> NSXPCConnection) {
        self.connect = connect
    }

    deinit { connection?.invalidate() }

    /// The next call opens a new connection. For when the helper was replaced.
    public func reset() {
        let old = lock.withLock { () -> NSXPCConnection? in
            defer { connection = nil }
            return connection
        }
        old?.invalidate()
    }

    /// A call that answers with JSON or a reason.
    public func ask<Answer: Decodable>(
        _ type: Answer.Type = Answer.self, within patience: TimeInterval,
        isolation: isolated (any Actor)? = #isolation,
        _ call: @escaping (WattDropHelperXPC, @escaping (Data?, String?) -> Void) -> Void
    ) async throws -> Answer {
        let data: Data = try await send(within: patience) { helper, finish in
            call(helper) { data, reason in
                finish(data.map { .success($0) } ?? .failure(reason.map { .refused($0) } ?? .unreadable))
            }
        }
        do { return try JSONDecoder().decode(Answer.self, from: data) } catch { throw Failure.unreadable }
    }

    /// Any other call. `finish` can be called more than once; the first counts.
    ///
    /// Runs where the caller does: messages have to leave in the order in which
    /// they were asked for, or a renewal could overtake giving the fan back.
    public func send<Answer>(
        within patience: TimeInterval, isolation: isolated (any Actor)? = #isolation,
        _ call: @escaping (WattDropHelperXPC, @escaping (Result<Answer, Failure>) -> Void) -> Void
    ) async throws -> Answer {
        try await withCheckedThrowingContinuation { continuation in
            let outcome = Outcome(continuation)
            DispatchQueue.global().asyncAfter(deadline: .now() + patience) { outcome.finish(.failure(.timedOut)) }
            // Called for this message if the connection breaks before its reply,
            // whether by interruption, by invalidation or by a refusal.
            let proxy = current().remoteObjectProxyWithErrorHandler { _ in outcome.finish(.failure(.unreachable)) }
            guard let helper = proxy as? WattDropHelperXPC else { return outcome.finish(.failure(.unreachable)) }
            call(helper, outcome.finish)
        }
    }

    private func current() -> NSXPCConnection {
        lock.withLock {
            if let connection { return connection }
            let new = connect()
            new.remoteObjectInterface = NSXPCInterface(with: WattDropHelperXPC.self)
            // An invalidated connection never works again. An interrupted one
            // does, and launchd starts the helper anew at the next message.
            new.invalidationHandler = { [weak self, weak new] in
                guard let self else { return }
                lock.withLock { if self.connection === new { self.connection = nil } }
            }
            new.resume()
            connection = new
            return new
        }
    }

    /// Resumes a continuation once, whoever comes first.
    private final class Outcome<Answer>: @unchecked Sendable {
        private let lock = NSLock()
        private var continuation: CheckedContinuation<Answer, Error>?

        init(_ continuation: CheckedContinuation<Answer, Error>) { self.continuation = continuation }

        func finish(_ result: Result<Answer, Failure>) {
            let waiting = lock.withLock { () -> CheckedContinuation<Answer, Error>? in
                defer { continuation = nil }
                return continuation
            }
            waiting?.resume(with: result.mapError { $0 })
        }
    }
}
