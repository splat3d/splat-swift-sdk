import Foundation

// MARK: - OSC answers
//
// Only the fields this client reads. The X6's full answers are in the test
// fixtures, e.g. one camera.listFiles entry:
//
//   {"name": "VID_20261212_183450_00_021.insv",
//    "fileUrl": "http://192.168.42.1:80/storage_internal/DCIM/Camera01/VID_20261212_183450_00_021.insv",
//    "size": 0, "dateTimeZone": "", "thumbnail": "", ...}
//
// `size` is 0 for every file, so the size comes from the file's own answer.

/// `GET /osc/info`.
struct InfoAnswer: Decodable, Sendable {
    let model: String
    let firmwareVersion: String
}

/// The results of `camera.listFiles`.
struct FileList: Decodable, Sendable {
    let entries: [FileEntry]
    let totalEntries: Int
}

struct FileEntry: Decodable, Sendable {
    let name: String
    let fileUrl: URL
}

/// Any OSC command's answer: `state` "done" with `results`, or "error".
struct CommandAnswer<Results: Decodable>: Decodable {
    let state: String
    let results: Results?
    let error: CommandError?
}

struct CommandError: Decodable {
    let code: String
    let message: String?
}

/// `camera.listFiles` for videos, one page.
struct ListFilesCommand: Encodable {

    struct Parameters: Encodable {
        var fileType = "video"
        let startPosition: Int
        let entryCount: Int
        let maxThumbSize: Int
    }

    var name = "camera.listFiles"
    let parameters: Parameters
}

enum Answers {

    static let done = "done"

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw OSCCameraError.unexpectedAnswer("unreadable \(T.self): \(error)")
        }
    }

    /// A command's results, or its error as ``OSCCameraError/refused(code:message:)``.
    static func results<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let answer = try decode(CommandAnswer<T>.self, from: data)

        if let error = answer.error {
            throw OSCCameraError.refused(code: error.code, message: error.message ?? "")
        }
        guard answer.state == done, let results = answer.results else {
            throw OSCCameraError.unexpectedAnswer("state \(answer.state) without results")
        }
        return results
    }

    /// The camera's error in `data`, if it holds one.
    static func refusal(in data: Data) -> OSCCameraError? {
        struct ErrorOnly: Decodable {
            let error: CommandError
        }

        guard let answer = try? JSONDecoder().decode(ErrorOnly.self, from: data) else {
            return nil
        }
        return .refused(code: answer.error.code, message: answer.error.message ?? "")
    }
}
