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
        /// Send the status, headers and body, then drop the connection, the
        /// way a camera falling asleep mid-download looks to URLSession.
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

    /// Time between two chunks of a `.stream` body.
    static let chunkInterval: TimeInterval = 0.01

    /// Set once the client has stopped listening to this request.
    private let stopLock = NSLock()
    private var isStopped = false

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

        DispatchQueue.global().asyncAfter(deadline: .now() + Self.answerDelay) {
            // Closed before the client hears the end, so the next request
            // can't be counted as overlapping this one.
            Self.locked {
                Self.inFlight -= 1
            }
            self.send(reply ?? .fail(.unsupportedURL))
        }
    }

    override func stopLoading() {
        stopLock.lock()
        defer {
            stopLock.unlock()
        }
        isStopped = true
    }

    private func send(_ reply: Reply) {
        switch reply {
        case .answer(let status, let headers, let body):
            respond(status: status, headers: headers, body: body)
            client?.urlProtocolDidFinishLoading(self)
        case .drop(let status, let headers, let body):
            respond(status: status, headers: headers, body: body)
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
        case .fail(let code):
            client?.urlProtocol(self, didFailWithError: URLError(code))
        case .stream(let status, let headers, let chunk, let count):
            respond(status: status, headers: headers, body: Data())
            stream(chunk, remaining: count)
        }
    }

    /// Send `remaining` more chunks, one every `chunkInterval`, while the
    /// client still listens.
    private func stream(_ chunk: Data, remaining: Int) {
        guard remaining > 0 else {
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        DispatchQueue.global().asyncAfter(deadline: .now() + Self.chunkInterval) {
            if self.stopped() {
                return
            }
            Self.locked {
                Self.sentBodyBytes += chunk.count
            }
            self.client?.urlProtocol(self, didLoad: chunk)
            self.stream(chunk, remaining: remaining - 1)
        }
    }

    private func stopped() -> Bool {
        stopLock.lock()
        defer {
            stopLock.unlock()
        }
        return isStopped
    }

    private func respond(status: Int, headers: [String: String], body: Data) {
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty {
            client?.urlProtocol(self, didLoad: body)
        }
    }
}
