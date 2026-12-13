import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
@testable import OSCCamera

/// The X6's recorded answers, and stub camera behaviours built on them.
enum Fixture {

    static let filesPath = "http://192.168.42.1:80/storage_internal/DCIM/Camera01/"

    /// A fixture file's bytes: `info`, `list-page-1`, `list-page-2`.
    static func data(_ name: String) -> Data {
        let url = Bundle.module.url(forResource: name, withExtension: "json", subdirectory: "Fixtures")!
        return try! Data(contentsOf: url)
    }

    /// The X6's /osc/info with another model.
    static func info(model: String) throws -> Data {
        var info = try JSONSerialization.jsonObject(with: data("info")) as! [String: Any]
        info["model"] = model
        return try JSONSerialization.data(withJSONObject: info)
    }

    /// A one-page camera.listFiles answer with these file names.
    static func list(_ names: [String]) -> Data {
        let entries = names.map { ["name": $0, "fileUrl": filesPath + $0, "size": 0] as [String: Any] }
        let answer: [String: Any] = [
            "name": "camera.listFiles",
            "state": "done",
            "results": ["entries": entries, "totalEntries": entries.count],
        ]
        return try! JSONSerialization.data(withJSONObject: answer)
    }

    /// A clip as `clips()` would list it.
    static func clip(_ name: String) -> CameraClip {
        let entry = FileEntry(name: name, fileUrl: URL(string: filesPath + name)!)
        return CameraClip(entry: entry)!
    }

    /// The X6's two pages, picked by the request's `startPosition`.
    static let listPages: StubCamera.Handler = { request in
        let start = (try? startPosition(of: request)) ?? -1
        let page = start == 0 ? "list-page-1" : "list-page-2"
        return .answer(status: 200, headers: [:], body: data(page))
    }

    /// The `startPosition` a camera.listFiles request asks for.
    static func startPosition(of request: URLRequest) throws -> Int {
        let command = try JSONSerialization.jsonObject(with: StubCamera.body(of: request)) as? [String: Any]
        let parameters = command?["parameters"] as? [String: Any]
        return try integer(parameters?["startPosition"])
    }

    /// `count` bytes that differ from one position to the next, so a
    /// misplaced chunk shows.
    static func bytes(count: Int) -> Data {
        Data((0..<count).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
    }

    /// A camera serving `clip` as the X6 does: 206 from the asked byte, 416
    /// past the end. `dropAfter` bytes into the clip, it falls silent.
    static func serving(_ clip: Data, dropAfter: Int?) -> StubCamera.Handler {
        { request in
            let total = clip.count
            let start = requestedStart(request)

            guard start < total else {
                return .answer(status: 416, headers: ["Content-Range": "bytes */\(total)"], body: Data())
            }

            let headers = ["Content-Range": "bytes \(start)-\(total - 1)/\(total)"]
            guard let dropAfter, dropAfter > start else {
                return .answer(status: 206, headers: headers, body: clip.subdata(in: start..<total))
            }
            return .drop(status: 206, headers: headers, body: clip.subdata(in: start..<dropAfter))
        }
    }

    /// N from `Range: bytes=N-`, or 0 without one.
    private static func requestedStart(_ request: URLRequest) -> Int {
        let range = request.value(forHTTPHeaderField: "Range") ?? "bytes=0-"
        let digits = range.dropFirst("bytes=".count).prefix { $0.isNumber }
        return Int(digits) ?? 0
    }

    /// `value` as an Int, or an error to fail the test with.
    private static func integer(_ value: Any?) throws -> Int {
        guard let number = value as? Int else {
            throw URLError(.cannotParseResponse)
        }
        return number
    }
}
