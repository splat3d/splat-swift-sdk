import XCTest
@testable import Splat3D

// MARK: - Upload content type
//
// An Insta360 `.insv` upload is labelled `video/x-insv`, and a `.zip` of
// photos `application/zip`, in the create body and on the upload PUT. Every
// other file stays `video/mp4`.

extension SplatClientTests {

    /// An empty-extension or custom-extension capture with some bytes in it.
    private func makeFile(named name: String) throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appendingPathComponent(name)
        try Data("video".utf8).write(to: url)
        return url
    }

    private func createBodyContentType() throws -> String? {
        let body = try XCTUnwrap(MockURLProtocol.requests(to: "/v1/scenes").first?.httpBody)
        let json = try JSONSerialization.jsonObject(with: body) as? [String: Any]
        return json?["content_type"] as? String
    }

    func testContentTypeFollowsTheExtension() {
        let cases: [(String, String)] = [
            ("a.insv", "video/x-insv"),
            ("a.INSV", "video/x-insv"),
            ("photos.zip", "application/zip"),
            ("photos.ZIP", "application/zip"),
            ("a.mp4", "video/mp4"),
            ("a.mov", "video/mp4"),
            ("capture", "video/mp4"),
        ]
        for (name, expected) in cases {
            let url = URL(fileURLWithPath: "/tmp/\(name)")
            XCTAssertEqual(SplatClient.uploadContentType(for: url), expected, name)
        }
    }

    func testInsvIsLabelledInCreateAndUpload() async throws {
        stubCreateAndUpload()
        MockURLProtocol.stub("\(Fixture.scenePath)/process", .json(200, Fixture.processAccepted))
        MockURLProtocol.stub(Fixture.scenePath, .json(200, Fixture.completeScene))

        _ = try await makeClient().createAndProcess(videoURL: try makeFile(named: "VID_001.INSV"))

        XCTAssertEqual(try createBodyContentType(), "video/x-insv")
        let put = MockURLProtocol.requests(to: "/upload").first
        XCTAssertEqual(put?.value(forHTTPHeaderField: "Content-Type"), "video/x-insv")
    }

    func testZipIsLabelledInCreateAndUpload() async throws {
        stubCreateAndUpload()
        MockURLProtocol.stub("\(Fixture.scenePath)/process", .json(200, Fixture.processAccepted))
        MockURLProtocol.stub(Fixture.scenePath, .json(200, Fixture.completeScene))

        _ = try await makeClient().createAndProcess(videoURL: try makeFile(named: "insp.zip"))

        XCTAssertEqual(try createBodyContentType(), "application/zip")
        let put = MockURLProtocol.requests(to: "/upload").first
        XCTAssertEqual(put?.value(forHTTPHeaderField: "Content-Type"), "application/zip")
    }

    func testMp4KeepsVideoMp4InCreateAndUpload() async throws {
        stubCreateAndUpload()
        MockURLProtocol.stub("\(Fixture.scenePath)/process", .json(200, Fixture.processAccepted))
        MockURLProtocol.stub(Fixture.scenePath, .json(200, Fixture.completeScene))

        _ = try await makeClient().createAndProcess(videoURL: try makeFile(named: "walk.mp4"))

        XCTAssertEqual(try createBodyContentType(), "video/mp4")
        let put = MockURLProtocol.requests(to: "/upload").first
        XCTAssertEqual(put?.value(forHTTPHeaderField: "Content-Type"), "video/mp4")
    }

    func testUploadVideoLabelsInsv() async throws {
        stubCreateAndUpload()

        let target = URL(string: "https://r2.dev/upload?token=xyz")!
        try await makeClient().uploadVideo(from: try makeFile(named: "a.insv"), to: target)

        let put = MockURLProtocol.requests(to: "/upload").first
        XCTAssertEqual(put?.value(forHTTPHeaderField: "Content-Type"), "video/x-insv")
    }
}
