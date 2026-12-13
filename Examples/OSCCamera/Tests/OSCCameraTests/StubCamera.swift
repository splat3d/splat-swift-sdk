import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import OSCCamera

/// A stubbed X6 for URLSession: each test says how it answers a request.
final class StubCamera: URLProtocol {

    /// What the stub does with one request.
    enum Reply {
        /// Answer with this status, headers and body.
        case answer(status: Int, headers: [String: String], body: Data)
        /// Send the status and headers, then the body in `chunkSize` pieces,
        /// one every `chunkInterval`, then drop the connection: a camera
        /// falling asleep mid-download.
        case drop(status: Int, headers: [String: String], body: Data)
        /// Fail before any answer, e.g. no camera on this Wi-Fi.
        case fail(URLError.Code)
        /// Send the status and headers, then `count` copies of `chunk`, one
        /// every `chunkInterval`, until the client stops listening.
        case stream(status: Int, headers: [String: String], chunk: Data, count: Int)
    }

    typealias Handler = @Sendable (URLRequest) -> Reply

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: Handler?
    nonisolated(unsafe) private static var seen: [URLRequest] = []
    nonisolated(unsafe) private static var inFlight = 0
    nonisolated(unsafe) private static var mostInFlight = 0
    nonisolated(unsafe) private static var sentBodyBytes = 0

    /// How long each answer takes, so overlapping requests would show.
    static let answerDelay: TimeInterval = 0.02

    /// Time between two chunks of a `.drop` or `.stream` body.
    static let chunkInterval: TimeInterval = 0.01

    /// Bytes in one chunk of a `.drop` body.
    static let chunkSize = 100_000

    /// How an answer ends.
    private enum Ending {
        case finish
        case fail(URLError.Code)
    }

    /// This request's state, under `stateLock`.
    private let stateLock = NSLock()
    private var isStopped = false
    private var isCounted = true

    #if canImport(Darwin)
    /// The run loop of the thread that called `startLoading`.
    private var clientRunLoop: CFRunLoop?
    #endif

    // MARK: Test side

    /// Start over with `handler` answering every request.
    static func reset(_ handler: @escaping Handler) {
        locked {
            self.handler = handler
            seen = []
            inFlight = 0
            mostInFlight = 0
            sentBodyBytes = 0
        }
    }

    /// The requests seen so far, in order.
    static var requests: [URLRequest] {
        locked { seen }
    }

    /// The most requests ever open at once.
    static var mostAtOnce: Int {
        locked { mostInFlight }
    }

    /// Body bytes a `.stream` answer has sent.
    static var streamedBytes: Int {
        locked { sentBodyBytes }
    }

    /// A camera that answers through this stub.
    static func camera(infoInterval: Duration = .zero) -> OSCCamera {
        OSCCamera(
            address: OSCCamera.cameraAddress,
            configuration: {
                let configuration = URLSessionConfiguration.ephemeral
                configuration.protocolClasses = [StubCamera.self]
                return configuration
            },
            infoInterval: infoInterval
        )
    }

    /// A request's body. URLSession hands a POST body to URLProtocol as a
    /// stream, not as `httpBody`.
    static func body(of request: URLRequest) -> Data {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else {
            return Data()
        }

        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        stream.open()
        defer {
            stream.close()
        }
        while stream.hasBytesAvailable {
            let count = stream.read(&buffer, maxLength: buffer.count)
            if count <= 0 {
                break
            }
            data.append(buffer, count: count)
        }
        return data
    }

    private static func locked<T>(_ work: () -> T) -> T {
        lock.lock()
        defer {
            lock.unlock()
        }
        return work()
    }

    // MARK: URLProtocol

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        let reply: Reply? = Self.locked {
            Self.seen.append(request)
            Self.inFlight += 1
            Self.mostInFlight = max(Self.mostInFlight, Self.inFlight)
            return Self.handler?(request)
        }

        #if canImport(Darwin)
        clientRunLoop = CFRunLoopGetCurrent()
        #endif
        later(Self.answerDelay) {
            self.send(reply ?? .fail(.unsupportedURL))
        }
    }

    override func stopLoading() {
        stateLock.lock()
        isStopped = true
        stateLock.unlock()

        uncount()
    }

    private func send(_ reply: Reply) {
        switch reply {
        case .answer(let status, let headers, let body):
            respond(status: status, headers: headers, body: body)
            end(.finish)
        case .drop(let status, let headers, let body):
            respond(status: status, headers: headers, body: Data())
            trickle(Self.chunks(of: body), then: .fail(.networkConnectionLost))
        case .fail(let code):
            end(.fail(code))
        case .stream(let status, let headers, let chunk, let count):
            respond(status: status, headers: headers, body: Data())
            trickle(Array(repeating: chunk, count: count)[...], then: .finish)
        }
    }

    /// Send `chunks`, one every `chunkInterval`, then `ending`, while the
    /// client still listens.
    private func trickle(_ chunks: ArraySlice<Data>, then ending: Ending) {
        guard let chunk = chunks.first else {
            end(ending)
            return
        }

        later(Self.chunkInterval) {
            Self.locked {
                Self.sentBodyBytes += chunk.count
            }
            self.client?.urlProtocol(self, didLoad: chunk)
            self.trickle(chunks.dropFirst(), then: ending)
        }
    }

    private func end(_ ending: Ending) {
        // Uncounted before the client hears the end, so the next request
        // can't be counted as overlapping this one.
        uncount()

        switch ending {
        case .finish:
            client?.urlProtocolDidFinishLoading(self)
        case .fail(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        }
    }

    /// Take this request out of `inFlight`, once.
    private func uncount() {
        stateLock.lock()
        let wasCounted = isCounted
        isCounted = false
        stateLock.unlock()

        if wasCounted {
            Self.locked {
                Self.inFlight -= 1
            }
        }
    }

    /// Run `work` on the client's thread after `delay`, unless the client
    /// has stopped listening by then.
    private func later(_ delay: TimeInterval, _ work: @escaping () -> Void) {
        DispatchQueue.global().asyncAfter(deadline: .now() + delay) {
            self.onClientThread {
                if self.stopped() {
                    return
                }
                work()
            }
        }
    }

    /// Apple's URLSession wants its URLProtocol client called on the thread
    /// that called `startLoading`; from another queue, macOS let a dropped
    /// download's bytes reach the delegate after its failure. Linux runs no
    /// run loop for URLProtocol, and keeps the order from any queue.
    private func onClientThread(_ work: @escaping () -> Void) {
        #if canImport(Darwin)
        CFRunLoopPerformBlock(clientRunLoop, CFRunLoopMode.commonModes.rawValue, work)
        CFRunLoopWakeUp(clientRunLoop)
        #else
        work()
        #endif
    }

    private func stopped() -> Bool {
        stateLock.lock()
        defer {
            stateLock.unlock()
        }
        return isStopped
    }

    /// `body` cut into `chunkSize` pieces.
    private static func chunks(of body: Data) -> ArraySlice<Data> {
        let starts = stride(from: body.startIndex, to: body.endIndex, by: chunkSize)
        let pieces = starts.map { body.subdata(in: $0..<min($0 + chunkSize, body.endIndex)) }
        return pieces[...]
    }

    private func respond(status: Int, headers: [String: String], body: Data) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty {
            client?.urlProtocol(self, didLoad: body)
        }
    }
}
