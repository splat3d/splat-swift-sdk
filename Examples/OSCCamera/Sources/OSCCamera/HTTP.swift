import Foundation
#if canImport(FoundationNetworking)
// Linux: URLSession lives here, without the Sendable marks Apple's has.
@preconcurrency import FoundationNetworking
#endif

enum HTTPMethod: String {
    case get = "GET"
    case post = "POST"
}

enum HTTPStatus {
    static let ok = 200
    static let partialContent = 206
    static let rangeNotSatisfiable = 416
}

enum HTTP {

    static let rangeHeader = "Range"
    static let contentRangeHeader = "Content-Range"

    /// The body of an OSC answer.
    ///
    /// The camera's own error, e.g. `{"state":"error","error":{"code":…}}`,
    /// is ``OSCCameraError/refused(code:message:)`` whatever the status, so
    /// it is read before the status is checked.
    static func answer(to request: URLRequest, on session: URLSession) async throws -> Data {
        let (data, response) = try await load(request, on: session)

        if let refusal = Answers.refusal(in: data) {
            throw refusal
        }
        guard response.statusCode == HTTPStatus.ok else {
            throw OSCCameraError.unexpectedAnswer("HTTP \(response.statusCode) from \(request.url?.path ?? "")")
        }
        return data
    }

    /// Send `request` and wait for its whole answer. Cancelling the task
    /// cancels the request.
    static func load(_ request: URLRequest, on session: URLSession) async throws -> (Data, HTTPURLResponse) {
        let pending = PendingTask()

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                let task = session.dataTask(with: request) { data, response, error in
                    if let error {
                        continuation.resume(throwing: CameraFailure.mapped(error))
                        return
                    }
                    guard let response = response as? HTTPURLResponse else {
                        continuation.resume(throwing: OSCCameraError.unexpectedAnswer("no HTTP response"))
                        return
                    }
                    continuation.resume(returning: (data ?? Data(), response))
                }
                pending.start(task)
            }
        } onCancel: {
            pending.cancel()
        }
    }
}

/// A data task that a cancel can reach before or after it starts.
final class PendingTask: @unchecked Sendable {
    // @unchecked: `task` and `isCancelled` are only touched under `lock`.

    private let lock = NSLock()
    private var task: URLSessionTask?
    private var isCancelled = false

    func start(_ task: URLSessionTask) {
        lock.lock()
        defer {
            lock.unlock()
        }

        self.task = task
        task.resume()
        if isCancelled {
            task.cancel()
        }
    }

    func cancel() {
        lock.lock()
        defer {
            lock.unlock()
        }

        isCancelled = true
        task?.cancel()
    }
}

/// A `Content-Range` header: `bytes 0-0/1585186335` on a 206, or
/// `bytes */1585186335` on a 416.
struct ContentRange: Equatable {

    static let unit = "bytes "

    /// The first byte sent, or nil when none was (`*`).
    let start: Int64?

    /// The whole file's size.
    let total: Int64

    init?(_ response: HTTPURLResponse) {
        guard let header = response.value(forHTTPHeaderField: HTTP.contentRangeHeader) else {
            return nil
        }
        self.init(header: header)
    }

    init?(header: String) {
        guard header.hasPrefix(Self.unit) else {
            return nil
        }

        // "0-0/1585186335" → "0-0" and "1585186335"
        let parts = header.dropFirst(Self.unit.count).split(separator: "/")
        guard parts.count == 2, let total = Int64(parts[1]) else {
            return nil
        }
        self.total = total

        if parts[0] == "*" {
            start = nil
            return
        }
        guard let first = parts[0].split(separator: "-").first, let start = Int64(first) else {
            return nil
        }
        self.start = start
    }
}

enum CameraFailure {

    /// A transport error as the caller sees it: a cancel stays a cancel, any
    /// other URL error means the camera can't be reached. Read through
    /// NSError so it works the same on Linux, where it doesn't bridge to
    /// URLError.
    static func mapped(_ error: Error) -> Error {
        let nsError = error as NSError
        guard nsError.domain == NSURLErrorDomain else {
            return error
        }
        guard nsError.code != NSURLErrorCancelled else {
            return CancellationError()
        }
        return OSCCameraError.unreachable
    }
}
