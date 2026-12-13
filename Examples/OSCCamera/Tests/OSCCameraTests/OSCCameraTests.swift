import XCTest
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import OSCCamera

// MARK: - OSCCamera tests
//
// The camera's answers are the X6's own, recorded on 2026-12-12 (firmware
// v1.3.59) with its serial number blanked: Fixtures/info.json and the two
// pages of camera.listFiles, 15 entries then 5.

final class OSCCameraTests: XCTestCase {

    /// The clip the X6 test downloaded, and its real size.
    private let clipName = "VID_20261212_183450_00_021.insv"
    private let clipSize: Int64 = 1_585_186_335

    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Connect

    func testConnectReadsTheX6() async throws {
        StubCamera.reset { _ in .answer(status: 200, headers: [:], body: Fixture.data("info")) }

        let info = try await StubCamera.camera().connect()

        XCTAssertEqual(info, CameraInfo(model: "Insta360 X6", firmwareVersion: "v1.3.59"))
        let request = try XCTUnwrap(StubCamera.requests.first)
        XCTAssertEqual(request.url?.absoluteString, "http://192.168.42.1/osc/info")
        XCTAssertEqual(request.value(forHTTPHeaderField: "X-XSRF-Protected"), "1")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
    }

    func testConnectRefusesOtherModels() async throws {
        let x5 = try Fixture.info(model: "Insta360 X5")
        StubCamera.reset { _ in .answer(status: 200, headers: [:], body: x5) }

        await XCTAssertThrows(OSCCameraError.unsupportedModel("Insta360 X5")) {
            _ = try await StubCamera.camera().connect()
        }
    }

    func testNoCameraIsUnreachable() async {
        StubCamera.reset { _ in .fail(.cannotConnectToHost) }

        await XCTAssertThrows(OSCCameraError.unreachable) {
            _ = try await StubCamera.camera().connect()
        }
    }

    func testInfoIsRateLimited() async throws {
        // Insta360 asks for /osc/info at most once a second; 0.3 s here.
        StubCamera.reset { _ in .answer(status: 200, headers: [:], body: Fixture.data("info")) }
        let camera = StubCamera.camera(infoInterval: .milliseconds(300))
        let clock = ContinuousClock()

        let start = clock.now
        _ = try await camera.connect()
        _ = try await camera.connect()

        XCTAssertGreaterThanOrEqual(clock.now - start, .milliseconds(300))
    }

    // MARK: List

    func testClipsPageAndDropProxies() async throws {
        StubCamera.reset(Fixture.listPages)

        let clips = try await StubCamera.camera().clips()

        // 20 entries: 10 clips, each with its .lrv proxy, which is dropped.
        XCTAssertEqual(clips.count, 10)
        XCTAssertEqual(clips.first?.name, clipName)
        XCTAssertEqual(clips.last?.name, "VID_20261203_201851_00_012.insv")
        XCTAssertTrue(clips.allSatisfy { $0.status == .importable })

        let starts = try StubCamera.requests.map { try Fixture.startPosition(of: $0) }
        XCTAssertEqual(starts, [0, 15])
    }

    func testListAsksForVideos() async throws {
        StubCamera.reset(Fixture.listPages)

        _ = try await StubCamera.camera().clips()

        let request = try XCTUnwrap(StubCamera.requests.first)
        XCTAssertEqual(request.httpMethod, "POST")
        XCTAssertEqual(request.url?.path, "/osc/commands/execute")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json;charset=utf-8")

        let command = try JSONSerialization.jsonObject(with: StubCamera.body(of: request)) as? [String: Any]
        let parameters = command?["parameters"] as? [String: Any]
        XCTAssertEqual(command?["name"] as? String, "camera.listFiles")
        XCTAssertEqual(parameters?["fileType"] as? String, "video")
    }

    func testLensSplitIsNotImportable() async throws {
        // One odd file must not hide the other clips: it is listed, marked.
        let list = Fixture.list([
            "VID_20180106_172302_10_005.insv",
            "VID_20180106_172302_00_005.insv",
            "VID_20180106_172302_01_006.insv",
        ])
        StubCamera.reset { _ in .answer(status: 200, headers: [:], body: list) }

        let clips = try await StubCamera.camera().clips()

        XCTAssertEqual(clips.map(\.status), [
            .notImportable(.lensSplit),
            .importable,
            .notImportable(.lensSplit),
        ])
    }

    func testRefusalCarriesCameraError() async {
        let refusal = Data(#"{"error":{"code":"invalidParameterName","message":"parameter is not supported."},"name":"camera.listFiles","state":"error"}"#.utf8)
        StubCamera.reset { _ in .answer(status: 400, headers: [:], body: refusal) }

        await XCTAssertThrows(OSCCameraError.refused(code: "invalidParameterName", message: "parameter is not supported.")) {
            _ = try await StubCamera.camera().clips()
        }
    }

    // MARK: Size

    func testSizeComesFromContentRange() async throws {
        StubCamera.reset { [clipSize] _ in
            .answer(status: 206, headers: ["Content-Range": "bytes 0-0/\(clipSize)"], body: Data([0]))
        }

        let size = try await StubCamera.camera().size(of: Fixture.clip(clipName))

        XCTAssertEqual(size, clipSize)
        XCTAssertEqual(StubCamera.requests.first?.value(forHTTPHeaderField: "Range"), "bytes=0-0")
    }

    func testSizeReadsNoBody() async throws {
        // A camera ignoring Range answers 200 with the whole clip, 10 MB
        // here, 1.6 GB for real: size(of:) must stop at the headers.
        let chunk = Data(count: 100_000)
        StubCamera.reset { _ in .stream(status: 200, headers: [:], chunk: chunk, count: 100) }

        await XCTAssertThrows(OSCCameraError.unexpectedAnswer("no size for \(clipName): HTTP 200")) {
            _ = try await StubCamera.camera().size(of: Fixture.clip(self.clipName))
        }

        // Unstopped, the stub would send another 30 chunks in this time.
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertLessThanOrEqual(StubCamera.streamedBytes, chunk.count)
    }

    // MARK: Download

    func testDownloadResumesPartial() async throws {
        let clip = Fixture.bytes(count: 3_000_000)
        let file = folder.appendingPathComponent(clipName)
        try clip.prefix(1_000_000).write(to: file)
        StubCamera.reset(Fixture.serving(clip, dropAfter: nil))
        let seen = ProgressLog()

        try await StubCamera.camera().download(Fixture.clip(clipName), to: file) { seen.add($0) }

        XCTAssertEqual(try Data(contentsOf: file), clip)
        XCTAssertEqual(StubCamera.requests.first?.value(forHTTPHeaderField: "Range"), "bytes=1000000-")
        XCTAssertEqual(seen.last, DownloadProgress(bytesWritten: 3_000_000, totalBytes: 3_000_000))
    }

    func testDropThenResume() async throws {
        // The camera falls asleep 1 MB in: the bytes stay, the next call
        // goes on from them.
        let clip = Fixture.bytes(count: 3_000_000)
        let file = folder.appendingPathComponent(clipName)
        let camera = StubCamera.camera()
        StubCamera.reset(Fixture.serving(clip, dropAfter: 1_000_000))

        await XCTAssertThrows(OSCCameraError.unreachable) {
            try await camera.download(Fixture.clip(self.clipName), to: file) { _ in }
        }
        XCTAssertEqual(try Data(contentsOf: file), clip.prefix(1_000_000))

        StubCamera.reset(Fixture.serving(clip, dropAfter: nil))
        try await camera.download(Fixture.clip(clipName), to: file) { _ in }

        XCTAssertEqual(try Data(contentsOf: file), clip)
        XCTAssertEqual(StubCamera.requests.first?.value(forHTTPHeaderField: "Range"), "bytes=1000000-")
    }

    func testIgnoredRangeStartsOver() async throws {
        let clip = Fixture.bytes(count: 2_000_000)
        let file = folder.appendingPathComponent(clipName)
        try Data(repeating: 0xFF, count: 500_000).write(to: file)
        StubCamera.reset { _ in .answer(status: 200, headers: [:], body: clip) }

        try await StubCamera.camera().download(Fixture.clip(clipName), to: file) { _ in }

        XCTAssertEqual(try Data(contentsOf: file), clip)
    }

    func testWholeFileIsLeftAsItIs() async throws {
        let clip = Fixture.bytes(count: 100_000)
        let file = folder.appendingPathComponent(clipName)
        try clip.write(to: file)
        StubCamera.reset(Fixture.serving(clip, dropAfter: nil))

        try await StubCamera.camera().download(Fixture.clip(clipName), to: file) { _ in }

        XCTAssertEqual(try Data(contentsOf: file), clip)
    }

    func testSplitClipNotDownloaded() async {
        let split = Fixture.clip("VID_20180106_172302_10_005.insv")
        StubCamera.reset { _ in .fail(.unsupportedURL) }

        await XCTAssertThrows(OSCCameraError.notImportable(split.name, .lensSplit)) {
            try await StubCamera.camera().download(split, to: self.folder.appendingPathComponent(split.name)) { _ in }
        }
        XCTAssertTrue(StubCamera.requests.isEmpty)
    }

    // MARK: Pacing

    func testOneRequestAtATime() async throws {
        // Insta360 asks for one request at a time, even from parallel calls.
        StubCamera.reset { [clipSize] request in
            switch request.url?.path {
            case "/osc/info":
                return .answer(status: 200, headers: [:], body: Fixture.data("info"))
            case "/osc/commands/execute":
                return Fixture.listPages(request)
            default:
                return .answer(status: 206, headers: ["Content-Range": "bytes 0-0/\(clipSize)"], body: Data([0]))
            }
        }
        let camera = StubCamera.camera()
        let clip = Fixture.clip(clipName)

        async let info = camera.connect()
        async let clips = camera.clips()
        async let size = camera.size(of: clip)
        _ = try await (info, clips, size)

        XCTAssertEqual(StubCamera.mostAtOnce, 1)
        XCTAssertEqual(StubCamera.requests.count, 4)
    }
}

// MARK: - Helpers

/// Progress reports, from the download's queue.
private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var reports: [DownloadProgress] = []

    func add(_ progress: DownloadProgress) {
        lock.lock()
        defer {
            lock.unlock()
        }
        reports.append(progress)
    }

    var last: DownloadProgress? {
        lock.lock()
        defer {
            lock.unlock()
        }
        return reports.last
    }
}

/// Assert that `work` throws exactly `expected`.
private func XCTAssertThrows(
    _ expected: OSCCameraError,
    file: StaticString = #filePath,
    line: UInt = #line,
    _ work: () async throws -> Void
) async {
    do {
        try await work()
        XCTFail("expected \(expected), nothing was thrown", file: file, line: line)
    } catch let error as OSCCameraError {
        XCTAssertEqual(error, expected, file: file, line: line)
    } catch {
        XCTFail("expected \(expected), got \(error)", file: file, line: line)
    }
}
