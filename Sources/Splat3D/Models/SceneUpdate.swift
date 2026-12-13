import Foundation

// MARK: - SceneUpdate

/// Changes for ``SplatClient/updateScene(id:_:)``.
///
/// Only fields that are set are sent; `nil` fields keep their current value.
///
/// ```swift
/// var update = SceneUpdate(title: "Kitchen")
/// update.visibility = .link
/// ```
///
/// An update sends ``visibility`` or the deprecated ``isPublic``, never both:
/// the API answers a body with both `422 invalid_input`. No initializer takes
/// both, and setting one replaces the other.
public struct SceneUpdate: Sendable, Equatable {

    /// New title, up to 200 characters. An empty string clears it.
    public var title: String?

    /// New address, up to 500 characters. An empty string clears it.
    public var address: String?

    /// New description, up to 2,000 characters. An empty string clears it.
    public var description: String?

    /// Who can open the scene: ``SceneVisibility/private``,
    /// ``SceneVisibility/link`` or ``SceneVisibility/public``. Needs API
    /// 1.15.0. Setting it replaces an ``isPublic`` set before; setting it to
    /// `nil` leaves one.
    public var visibility: SceneVisibility? {
        get {
            guard case .visibility(let value) = access else {
                return nil
            }
            return value
        }
        set {
            if let newValue {
                access = .visibility(newValue)
                return
            }

            // Clear only a visibility: an isPublic set before still goes.
            if case .visibility = access {
                access = nil
            }
        }
    }

    /// Whether the scene is publicly viewable, as APIs before 1.15.0 set it.
    ///
    /// `true` makes a private scene public and leaves a link-only one as it
    /// is; `false` makes any scene private. Setting it replaces a
    /// ``visibility`` set before; setting it to `nil` leaves one.
    @available(*, deprecated, message: "Use visibility, which can also make a scene link-only.")
    public var isPublic: Bool? {
        get {
            guard case .isPublic(let value) = access else {
                return nil
            }
            return value
        }
        set {
            if let newValue {
                access = .isPublic(newValue)
                return
            }

            // Clear only an isPublic: a visibility set before still goes.
            if case .isPublic = access {
                access = nil
            }
        }
    }

    /// The one access field the update sends, so a body never carries both
    /// `visibility` and `is_public`, which the API refuses.
    private(set) var access: Access?

    /// An access field, as the PATCH body names it.
    enum Access: Sendable, Equatable {

        /// `visibility`, e.g. `"link"`.
        case visibility(SceneVisibility)

        /// `is_public`, from before API 1.15.0.
        case isPublic(Bool)
    }

    /// Create an update. Omitted fields are left unchanged.
    public init(
        title: String? = nil,
        address: String? = nil,
        description: String? = nil,
        visibility: SceneVisibility? = nil
    ) {
        self.title = title
        self.address = address
        self.description = description
        self.access = visibility.map(Access.visibility)
    }

    /// Create an update that sets `is_public`, as before API 1.15.0.
    /// Omitted fields are left unchanged.
    @available(*, deprecated, message: "Pass visibility, which can also make a scene link-only.")
    public init(
        title: String? = nil,
        address: String? = nil,
        description: String? = nil,
        isPublic: Bool?
    ) {
        self.title = title
        self.address = address
        self.description = description
        self.access = isPublic.map(Access.isPublic)
    }
}
