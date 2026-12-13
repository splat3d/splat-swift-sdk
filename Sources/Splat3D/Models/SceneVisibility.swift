import Foundation

// MARK: - SceneVisibility

/// Who can open a scene's ``SplatScene/viewerURL``, for
/// ``SplatScene/visibility`` and ``SceneUpdate/visibility``. From API 1.15.0 on.
///
/// The set is open, like ``SceneStatus``: a visibility the API adds later
/// decodes with its raw value, so `switch` with a `default`.
///
/// ```swift
/// switch scene.visibility {
/// case .private: print("Only you")
/// case .link: print("Anyone with the link")
/// case .public: print("Anyone")
/// default: print(scene.visibility)
/// }
/// ```
public struct SceneVisibility: RawRepresentable, Hashable, Codable, Sendable, CaseIterable, CustomStringConvertible {

    /// The visibility as the API names it, e.g. `"link"`.
    public let rawValue: String

    /// A visibility from its API name. Names this SDK doesn't know are kept as they are.
    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// Only you, signed in to Splat3D.
    public static let `private` = SceneVisibility(rawValue: "private")

    /// Anyone with the link. The gallery doesn't list the scene.
    public static let link = SceneVisibility(rawValue: "link")

    /// Anyone. The gallery may list the scene.
    public static let `public` = SceneVisibility(rawValue: "public")

    /// Every visibility this SDK names.
    public static let allCases: [SceneVisibility] = [.private, .link, .public]

    public var description: String {
        rawValue
    }
}
