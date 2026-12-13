import Foundation
#if canImport(FoundationNetworking)
// Linux: URLSession lives here, without the Sendable marks Apple's has.
@preconcurrency import FoundationNetworking
#endif

/// The HTTP side of ``OSCCamera``: every request, one at a time.
actor CameraConnection {

    static let infoPath = "/osc/info"
    static let executePath = "/osc/commands/execute"

    /// Every OSC call carries these (Insta360's OSC guide).
    static let oscHeaders = [
        "Content-Type": "application/json;charset=utf-8",
        "Accept": "application/json",
        "X-XSRF-Protected": "1",
    ]

    /// The X6 answers 15 entries a page, whatever `entryCount` asks.
    static let pageSize = 15

    /// No thumbnails: the X6 sends them empty anyway.
    static let noThumbnails = 0

    /// Seconds without a byte before a request gives up. An X6 that falls
    /// asleep goes silent without closing the connection.
    static let silenceTimeout: TimeInterval = 30

    /// The `Range` value that asks for a file's first byte.
    static let firstByte = "bytes=0-0"

    let address: URL
    let configuration: @Sendable () -> URLSessionConfiguration
    let session: URLSession

    private let infoInterval: Duration
    private let clock = ContinuousClock()

    /// When `/osc/info` was last asked for.
    private var lastInfo: ContinuousClock.Instant?

    /// The latest request queued: the next one waits for it to end.
    private var queue: Task<Void, Never>?

    init(address: URL, configuration: @escaping @Sendable () -> URLSessionConfiguration, infoInterval: Duration) {
        self.address = address
        self.configuration = configuration
        self.infoInterval = infoInterval
        session = URLSession(configuration: configuration())
    }

    // MARK: Calls

    /// `GET /osc/info`: which camera this is.
    func info() async throws -> InfoAnswer {
        try await serially { [self] in
            try await waitForInfoSlot()

            let request = oscRequest(Self.infoPath, method: .get)
            let data = try await HTTP.answer(to: request, on: session)
            return try Answers.decode(InfoAnswer.self, from: data)
        }
    }

    /// Every video entry, page after page until the camera's total.
    func listVideos() async throws -> [FileEntry] {
        var entries: [FileEntry] = []

        while true {
            let page = try await listPage(from: entries.count)
            entries += page.entries

            // An empty page ends it too, in case the total is wrong.
            if page.entries.isEmpty || entries.count >= page.totalEntries {
                return entries
            }
        }
    }

    /// A file's size, from the total in the answer to a one-byte request:
    /// `Content-Range: bytes 0-0/1585186335`.
    func size(of url: URL) async throws -> Int64 {
        try await serially { [self] in
            var request = URLRequest(url: url, timeoutInterval: Self.silenceTimeout)
            request.setValue(Self.firstByte, forHTTPHeaderField: HTTP.rangeHeader)

            // Headers only: a camera that ignored Range would send the clip.
            let response = try await HeaderProbe.headers(of: request, configuration: configuration())
            guard response.statusCode == HTTPStatus.partialContent, let range = ContentRange(response) else {
                throw OSCCameraError.unexpectedAnswer("no size for \(url.lastPathComponent): HTTP \(response.statusCode)")
            }
            return range.total
        }
    }

    /// Download `url` into `file`, after the bytes already there.
    func download(_ url: URL, to file: URL, progress: @escaping @Sendable (DownloadProgress) -> Void) async throws {
        try await serially { [self] in
            try await FileDownload.run(url, to: file, configuration: configuration(), progress: progress)
        }
    }

    // MARK: Requests

    /// One `camera.listFiles` page of videos, from entry `start`.
    private func listPage(from start: Int) async throws -> FileList {
        let command = ListFilesCommand(
            parameters: .init(startPosition: start, entryCount: Self.pageSize, maxThumbSize: Self.noThumbnails)
        )
        let body = try JSONEncoder().encode(command)

        return try await serially { [self] in
            var request = oscRequest(Self.executePath, method: .post)
            request.httpBody = body

            let data = try await HTTP.answer(to: request, on: session)
            return try Answers.results(FileList.self, from: data)
        }
    }

    /// An OSC request to `path`, with Insta360's headers.
    nonisolated private func oscRequest(_ path: String, method: HTTPMethod) -> URLRequest {
        var request = URLRequest(url: address.appendingPathComponent(path), timeoutInterval: Self.silenceTimeout)
        request.httpMethod = method.rawValue

        for (name, value) in Self.oscHeaders {
            request.setValue(value, forHTTPHeaderField: name)
        }
        return request
    }

    // MARK: Pacing

    /// Run `call` after every request queued before it has ended.
    ///
    /// Each call chains onto the last, so requests reach the camera in the
    /// order they were made, one at a time. Cancelling the caller cancels
    /// its call, and the queue moves on.
    private func serially<T: Sendable>(_ call: @escaping @Sendable () async throws -> T) async throws -> T {
        let before = queue
        let current = Task {
            await before?.value
            try Task.checkCancellation()
            return try await call()
        }
        queue = Task {
            _ = await current.result
        }

        return try await withTaskCancellationHandler {
            try await current.value
        } onCancel: {
            current.cancel()
        }
    }

    /// Wait until `/osc/info` may be asked again, and take the slot.
    private func waitForInfoSlot() async throws {
        if let lastInfo {
            try await clock.sleep(until: lastInfo.advanced(by: infoInterval), tolerance: nil)
        }
        lastInfo = clock.now
    }
}
