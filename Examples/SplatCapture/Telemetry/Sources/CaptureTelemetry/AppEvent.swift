// MARK: - What the app reports
//
// Every analytics event SplatCapture sends, with its properties. Names and
// keys are fixed here, and every free string goes through `Identifier`, so
// no call site can put an email, an API key, a file name or a place into
// an event. `Telemetry` adds the app's version and build to each one.

/// One property value, in the types PostHog stores.
public enum TelemetryValue: Equatable, Sendable {
    case string(String)
    case int(Int)
    case bool(Bool)

    /// The value as the vendor SDK takes it.
    public var raw: Any {
        switch self {
        case .string(let value):
            return value
        case .int(let value):
            return value
        case .bool(let value):
            return value
        }
    }
}

/// Where a scene's source came from.
public enum SceneSource: String, Sendable {
    case capture
    case import360 = "import_360"
}

/// What a 360° import was: one .insv, a set of .insp photos, or a zip.
public enum ImportKind: String, Sendable {
    case video
    case photos
    case zip
}

/// Where something stopped.
public enum FailureStage: String, Sendable {
    case signIn = "sign_in"
    case scanStart = "scan_start"
    case recording
    case importing = "import"
    case uploading
    case launching
    case processing
}

public enum AppEvent: Equatable, Sendable {
    /// The app came to the front: launched, or back from the background.
    case appOpened
    /// The website's sign-in finished and the device has a key.
    case signedIn
    /// Scanning started. The preset is picked when it stops.
    case captureStarted
    /// A scan was stopped and saved, about to upload.
    case captureFinished(preset: String, seconds: Int)
    /// 360° files were picked or shared to the app, and accepted.
    case imported360(kind: ImportKind, files: Int)
    /// The API accepted a scene's launch: it is processing and was charged.
    case sceneLaunched(preset: String, source: SceneSource)
    /// A scene finished processing.
    case sceneReady(preset: String, source: SceneSource)
    /// A scene opened in the 3D viewer.
    case viewedIn3D
    /// Something stopped with `code`: the API's error code where there is
    /// one (`insufficient_credits`), else the app's (`connection`).
    /// `resumes` says the capture waits and picks up by itself.
    case failed(stage: FailureStage, code: String, resumes: Bool)

    public var name: String {
        switch self {
        case .appOpened:
            return "app_opened"
        case .signedIn:
            return "app_signed_in"
        case .captureStarted:
            return "app_capture_started"
        case .captureFinished:
            return "app_capture_finished"
        case .imported360:
            return "app_360_imported"
        case .sceneLaunched:
            return "app_scene_launched"
        case .sceneReady:
            return "app_scene_ready"
        case .viewedIn3D:
            return "app_scene_viewed"
        case .failed:
            return "app_failed"
        }
    }

    /// The event's own properties, without the ones every event gets.
    public var properties: [String: TelemetryValue] {
        switch self {
        case .appOpened, .signedIn, .captureStarted, .viewedIn3D:
            return [:]
        case .captureFinished(let preset, let seconds):
            return ["preset": .string(Identifier.clean(preset)), "seconds": .int(max(seconds, 0))]
        case .imported360(let kind, let files):
            return ["kind": .string(kind.rawValue), "files": .int(max(files, 0))]
        case .sceneLaunched(let preset, let source), .sceneReady(let preset, let source):
            return ["preset": .string(Identifier.clean(preset)), "source": .string(source.rawValue)]
        case .failed(let stage, let code, let resumes):
            return ["stage": .string(stage.rawValue), "code": .string(Identifier.clean(code)), "resumes": .bool(resumes)]
        }
    }
}

/// The only free strings events carry: codes and preset names such as
/// `queue_full` or `standard`. Anything else, an email, a file name, a
/// message or a key, is sent as `other`.
public enum Identifier {

    public static let other = "other"

    private static let maxLength = 40
    private static let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789_")
    /// A Splat3D API key's prefix: short enough to pass the rest.
    private static let keyPrefix = "s3d_"

    public static func clean(_ value: String) -> String {
        guard !value.isEmpty, value.count <= maxLength, value.allSatisfy(allowed.contains) else {
            return other
        }
        guard !value.hasPrefix(keyPrefix) else {
            return other
        }
        return value
    }
}
