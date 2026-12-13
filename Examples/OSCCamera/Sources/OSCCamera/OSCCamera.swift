import Foundation
#if canImport(FoundationNetworking)
// Linux: URLSession lives here, without the Sendable marks Apple's has.
@preconcurrency import FoundationNetworking
#endif

// MARK: - OSCCamera
//
// An Insta360 X6 serves OSC (Google's Open Spherical Camera HTTP API) on its
// own Wi-Fi, so an app on that Wi-Fi can list and download its clips with no
// Insta360 SDK. What each call asks the camera:
//
//   connect()              GET  /osc/info                the camera is an X6?
//   clips()                POST /osc/commands/execute    camera.listFiles, 15 a page
//   size(of:)              GET  <fileUrl>, Range 0-0     the Content-Range total
//   download(_:to:...)     GET  <fileUrl>, Range N-      resumes after N bytes on disk
//
// Insta360 asks for one request at a time, so each call waits for the one
// before it to end, a download included.

/// An Insta360 X6, reached over its own Wi-Fi.
///
/// The phone must already be on the camera's Wi-Fi. Methods throw
/// ``OSCCameraError``, or `CancellationError` when the task is cancelled.
///
/// The X6 can fall asleep mid-download and stays silent until someone
/// touches it. The download then throws ``OSCCameraError/unreachable`` and
/// keeps the bytes it wrote: wake the camera and call
/// ``download(_:to:progress:)`` again to go on from there.
public final class OSCCamera: Sendable {

    /// The only camera tested, and so the only one accepted.
    static let supportedModel = "Insta360 X6"

    /// Where the X6 answers on its own Wi-Fi (Insta360's OSC guide).
    static let cameraAddress = URL(string: "http://192.168.42.1")!

    /// Insta360 asks for `/osc/info` at most once a second.
    static let infoInterval: Duration = .seconds(1)

    private let connection: CameraConnection

    /// The camera at the X6's address on its own Wi-Fi.
    public convenience init() {
        self.init(
            address: Self.cameraAddress,
            configuration: { .ephemeral },
            infoInterval: Self.infoInterval
        )
    }

    /// Tests point it at a stubbed session and a shorter info interval.
    init(
        address: URL,
        configuration: @escaping @Sendable () -> URLSessionConfiguration,
        infoInterval: Duration
    ) {
        connection = CameraConnection(address: address, configuration: configuration, infoInterval: infoInterval)
    }

    /// Check that the camera is an X6, and read its firmware version.
    ///
    /// - Throws: ``OSCCameraError/unsupportedModel(_:)`` for any other model,
    ///   ``OSCCameraError/unreachable`` when nothing answers.
    public func connect() async throws -> CameraInfo {
        let info = try await connection.info()

        guard info.model == Self.supportedModel else {
            throw OSCCameraError.unsupportedModel(info.model)
        }
        return CameraInfo(model: info.model, firmwareVersion: info.firmwareVersion)
    }

    /// Every clip on the camera, in the camera's order: newest first.
    ///
    /// Only `.insv` files: the `.lrv` the X6 writes beside each clip is a
    /// low-resolution proxy. A file that holds one lens of a split clip is
    /// listed but not importable, so the app can show it greyed out.
    public func clips() async throws -> [CameraClip] {
        let entries = try await connection.listVideos()
        return entries.compactMap(CameraClip.init(entry:))
    }

    /// The clip's size in bytes.
    ///
    /// The camera's list says 0 for every file, so this asks for the clip's
    /// first byte and reads the total from the answer.
    public func size(of clip: CameraClip) async throws -> Int64 {
        try await connection.size(of: clip.url)
    }

    /// Download `clip` to `file`, going on from the bytes already in it.
    ///
    /// - Parameters:
    ///   - file: a file URL. A missing file is created; one already whole is
    ///     left as it is.
    ///   - progress: called on a background queue about every megabyte, and
    ///     once at the end.
    /// - Throws: ``OSCCameraError/unreachable`` when the camera stops
    ///   answering; `file` keeps what was written. ``OSCCameraError/notImportable(_:_:)``
    ///   for a clip that isn't, before any request.
    public func download(
        _ clip: CameraClip,
        to file: URL,
        progress: @escaping @Sendable (DownloadProgress) -> Void
    ) async throws {
        if case .notImportable(let refusal) = clip.status {
            throw OSCCameraError.notImportable(clip.name, refusal)
        }

        try await connection.download(clip.url, to: file, progress: progress)
    }
}

/// The camera that answered ``OSCCamera/connect()``.
public struct CameraInfo: Equatable, Sendable {

    /// E.g. "Insta360 X6".
    public let model: String

    /// E.g. "v1.3.59".
    public let firmwareVersion: String
}

/// How far a download has got.
public struct DownloadProgress: Equatable, Sendable {

    /// Bytes in the file so far, those from earlier calls included.
    public let bytesWritten: Int64

    /// The clip's size.
    public let totalBytes: Int64

    /// From 0 to 1.
    public var fractionCompleted: Double {
        guard totalBytes > 0 else {
            return 0
        }
        return Double(bytesWritten) / Double(totalBytes)
    }
}
