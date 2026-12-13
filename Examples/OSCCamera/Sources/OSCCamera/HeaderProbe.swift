import Foundation
#if canImport(FoundationNetworking)
// Linux: URLSession lives here, without the Sendable marks Apple's has.
@preconcurrency import FoundationNetworking
#endif

/// The headers of an answer, and none of its body.
///
/// The task is cancelled as soon as the headers arrive, whatever the
/// status. A camera that ignores `Range: bytes=0-0` and answers 200 with
/// the whole clip then costs nothing, where loading the answer would pull
/// 1.6 GB into memory and get the app killed.
final class HeaderProbe: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    // @unchecked: the `var`s below are only touched on `queue`, the
    // session's serial delegate queue.

    private let queue: OperationQueue
    private var continuation: CheckedContinuation<HTTPURLResponse, Error>?
    private var response: HTTPURLResponse?

    private override init() {
        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    /// Send `request`, and return its answer's status and headers.
    static func headers(of request: URLRequest, configuration: URLSessionConfiguration) async throws -> HTTPURLResponse {
        let probe = HeaderProbe()
        let session = URLSession(configuration: configuration, delegate: probe, delegateQueue: probe.queue)
        defer {
            // The session holds its delegate until it is invalidated.
            session.finishTasksAndInvalidate()
        }
        let task = session.dataTask(with: request)

        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Hand over on the delegate queue, before any callback can run.
                probe.queue.addOperation {
                    probe.continuation = continuation
                    task.resume()
                }
            }
        } onCancel: {
            task.cancel()
        }
    }

    // MARK: URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        self.response = response as? HTTPURLResponse
        completionHandler(.cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        // Not expected after `.cancel`; stop anyway rather than read on.
        dataTask.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        continuation?.resume(with: result(of: error))
        continuation = nil
    }

    /// The headers if they came, whatever ended the task after them.
    private func result(of error: Error?) -> Result<HTTPURLResponse, Error> {
        if let response {
            return .success(response)
        }
        if let error {
            return .failure(CameraFailure.mapped(error))
        }
        return .failure(OSCCameraError.unexpectedAnswer("no HTTP response"))
    }
}
