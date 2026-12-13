import Foundation

/// One clip on the camera: an Insta360 `.insv`, both lenses in one file.
public struct CameraClip: Equatable, Identifiable, Sendable {

    /// Whether Splat3D can train the clip as the camera recorded it.
    public enum Status: Equatable, Sendable {
        case importable
        case notImportable(Refusal)
    }

    /// Why a clip is not importable, to show beside it.
    public enum Refusal: Equatable, Sendable {

        /// The file holds one lens of a clip recorded as two files, the way
        /// older cameras do: `VID_…_10_….insv` beside `VID_…_00_….insv`.
        /// Splat3D needs both lenses in one file. The X6 writes one file.
        case lensSplit
    }

    /// The camera's file name, e.g. `VID_20261212_183450_00_021.insv`.
    public let name: String

    public let status: Status

    /// Where the camera serves the file.
    let url: URL

    public var id: String {
        name
    }
}

extension CameraClip {

    static let videoExtension = "insv"

    /// The lens field of a file that holds one lens of a split clip, as in
    /// `VID_20180106_172302_10_005.insv`. The X6 writes `00`.
    static let splitLensFields: Set<String> = ["10", "01"]

    /// The clip a `camera.listFiles` entry names, or nil for anything but an
    /// `.insv`, such as the `.lrv` proxy the X6 writes beside each clip.
    init?(entry: FileEntry) {
        guard entry.name.lowercased().hasSuffix("." + Self.videoExtension) else {
            return nil
        }

        name = entry.name
        url = entry.fileUrl
        status = Self.status(of: entry.name)
    }

    /// `.notImportable(.lensSplit)` for one lens of a split clip.
    static func status(of name: String) -> Status {
        // VID_20261212_183450_00_021.insv → VID, 20261212, 183450, 00, 021:
        // the lens field is the one before the clip number.
        let stem = name.dropLast(videoExtension.count + 1)
        let fields = stem.split(separator: "_").map(String.init)

        guard let lens = fields.dropLast().last, splitLensFields.contains(lens) else {
            return .importable
        }
        return .notImportable(.lensSplit)
    }
}
