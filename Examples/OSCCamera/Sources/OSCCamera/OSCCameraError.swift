import Foundation

/// Errors thrown by ``OSCCamera``.
public enum OSCCameraError: Error, LocalizedError, Equatable, Sendable {

    /// Nothing answers, or the camera stopped answering mid-call.
    ///
    /// Usually the X6 fell asleep: it goes silent, even mid-download, until
    /// someone touches it. Ask the user to wake the camera and to check the
    /// phone is on its Wi-Fi, then try again. A download goes on from the
    /// bytes it already wrote.
    case unreachable

    /// The camera is not an X6, the only model tested. Carries the model
    /// it reports, e.g. "Insta360 X5".
    case unsupportedModel(String)

    /// ``OSCCamera/download(_:to:progress:)`` was given a clip that is not
    /// importable. Carries the clip's name and why.
    case notImportable(String, CameraClip.Refusal)

    /// The camera refused an OSC command, with its error code and message,
    /// e.g. `invalidParameterName`, "parameter is not supported.".
    case refused(code: String, message: String)

    /// The camera answered in a way the X6 didn't in testing: a status, a
    /// body or a header this client can't use. Carries what was wrong.
    case unexpectedAnswer(String)

    public var errorDescription: String? {
        switch self {
        case .unreachable:
            return "The camera isn't answering. Wake it, check the phone is on its Wi-Fi, and try again."
        case .unsupportedModel(let model):
            return "\(model) isn't supported yet: only the Insta360 X6 is."
        case .notImportable(let name, .lensSplit):
            return "\(name) holds one lens of a clip recorded as two files. Splat3D needs both lenses in one file."
        case .refused(let code, let message):
            return "The camera refused the request (\(code)): \(message)"
        case .unexpectedAnswer(let detail):
            return "The camera's answer couldn't be read: \(detail)"
        }
    }
}
