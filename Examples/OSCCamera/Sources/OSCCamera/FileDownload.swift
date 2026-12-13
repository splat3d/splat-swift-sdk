import Foundation
#if canImport(FoundationNetworking)
// Linux: URLSession lives here, without the Sendable marks Apple's has.
@preconcurrency import FoundationNetworking
#endif

/// One download: a data task whose bytes go straight into the file, so a
/// 1.6 GB clip never sits in memory, and whose partial file the next call
/// goes on from.
///
/// What the camera may answer to `Range: bytes=N-`, N being the bytes
/// already in the file:
///
///   206  Content-Range: bytes N-…/1585186335   append from N
///   200  the whole file (Range ignored)         start the file over
///   416  Content-Range: bytes */1585186335      already whole, if N is that total
final class FileDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    // @unchecked: the `var`s below are only touched on `queue`, the
    // session's serial delegate queue.

    /// Report progress about every megabyte, not on every packet.
    static let progressStep: Int64 = 1 << 20

    /// `expectedContentLength` when the answer gives no `Content-Length`.
    static let unknownLength: Int64 = -1

    /// How the camera's answer ended the download before its bytes did.
    private enum Outcome {
        case alreadyWhole
        case failed(Error)
    }

    private let file: URL
    private let progress: @Sendable (DownloadProgress) -> Void
    private let queue: OperationQueue

    private var continuation: CheckedContinuation<Void, Error>?
    private var handle: FileHandle?
    private var written: Int64
    private var total: Int64 = 0
    private var reported: Int64 = 0
    private var outcome: Outcome?

    private init(file: URL, progress: @escaping @Sendable (DownloadProgress) -> Void) {
        self.file = file
        self.progress = progress
        written = Self.bytes(in: file)

        queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
    }

    /// Download `url` into `file`, from the bytes already there.
    static func run(
        _ url: URL,
        to file: URL,
        configuration: URLSessionConfiguration,
        progress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws {
        let download = FileDownload(file: file, progress: progress)
        let session = URLSession(configuration: configuration, delegate: download, delegateQueue: download.queue)
        defer {
            // The session holds its delegate until it is invalidated.
            session.finishTasksAndInvalidate()
        }

        var request = URLRequest(url: url, timeoutInterval: CameraConnection.silenceTimeout)
        request.setValue("bytes=\(download.written)-", forHTTPHeaderField: HTTP.rangeHeader)
        let task = session.dataTask(with: request)

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                // Hand over on the delegate queue, before any callback can run.
                download.queue.addOperation {
                    download.continuation = continuation
                    task.resume()
                }
            }
        } onCancel: {
            task.cancel()
        }
    }

    /// The size of `file` on disk now, or 0 when there is none yet. Not
    /// `URL.resourceValues`: Apple's caches them on the URL, and the same
    /// URL comes back after a failed download.
    private static func bytes(in file: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
        let size = attributes?[.size] as? NSNumber
        return size?.int64Value ?? 0
    }

    // MARK: URLSessionDataDelegate

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        do {
            try open(for: response)
        } catch {
            outcome = .failed(error)
        }

        if outcome == nil {
            completionHandler(.allow)
            return
        }
        completionHandler(.cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let handle else {
            return
        }

        do {
            try handle.write(contentsOf: data)
        } catch {
            outcome = .failed(error)
            dataTask.cancel()
            return
        }

        written += Int64(data.count)
        if written - reported >= Self.progressStep {
            report()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? handle?.close()
        handle = nil

        let result = result(of: error)
        report()

        continuation?.resume(with: result)
        continuation = nil
    }

    // MARK: Steps

    /// Read the camera's answer and open the file where its bytes go.
    private func open(for response: URLResponse) throws {
        guard let response = response as? HTTPURLResponse else {
            throw OSCCameraError.unexpectedAnswer("no HTTP response")
        }

        switch response.statusCode {
        case HTTPStatus.partialContent:
            try append(after: ContentRange(response))
        case HTTPStatus.ok:
            try startOver(total: response.expectedContentLength)
        case HTTPStatus.rangeNotSatisfiable:
            try checkWhole(ContentRange(response))
        default:
            throw OSCCameraError.unexpectedAnswer("HTTP \(response.statusCode) for \(file.lastPathComponent)")
        }
    }

    /// 206: the bytes from `written` on.
    private func append(after range: ContentRange?) throws {
        guard let range, range.start == written else {
            throw OSCCameraError.unexpectedAnswer("a range that doesn't start at byte \(written)")
        }

        total = range.total
        try openFile()
        try handle?.seekToEnd()
    }

    /// 200: the camera ignored `Range` and sends the whole file.
    private func startOver(total: Int64) throws {
        self.total = total
        written = 0
        try? FileManager.default.removeItem(at: file)
        try openFile()
    }

    /// 416: nothing after `written`. Fine if the file is already whole.
    private func checkWhole(_ range: ContentRange?) throws {
        guard let range, range.total == written else {
            throw OSCCameraError.unexpectedAnswer("no bytes after byte \(written)")
        }

        total = range.total
        outcome = .alreadyWhole
    }

    private func openFile() throws {
        if !FileManager.default.fileExists(atPath: file.path) {
            FileManager.default.createFile(atPath: file.path, contents: nil)
        }
        handle = try FileHandle(forWritingTo: file)
    }

    private func report() {
        guard total > 0 else {
            return
        }
        reported = written
        progress(DownloadProgress(bytesWritten: written, totalBytes: total))
    }

    /// How the download ended, as the caller sees it.
    private func result(of error: Error?) -> Result<Void, Error> {
        switch outcome {
        case .alreadyWhole:
            return .success(())
        case .failed(let failure):
            return .failure(failure)
        case nil:
            break
        }

        if let error {
            return .failure(CameraFailure.mapped(error))
        }

        // A whole file sent without its length is done when it ends.
        if total == Self.unknownLength {
            total = written
        }

        // The connection closed early without an error: the next call goes on.
        guard written == total else {
            return .failure(OSCCameraError.unreachable)
        }
        return .success(())
    }
}
