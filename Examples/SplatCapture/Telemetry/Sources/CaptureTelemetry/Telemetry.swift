import Foundation

// MARK: - Analytics and crash reports
//
//   app ── record(event) ──────> Telemetry ── + app_version, app_build ──> AnalyticsClient
//       ── identify(userID) ──>            ── user id ──────────────────> AnalyticsClient, CrashReporter
//       ── signedOut() ───────>            ── reset ────────────────────> AnalyticsClient, CrashReporter
//
// A missing client reports nothing: no key, no DSN, a staging build, the
// Simulator or a preview. The app installs one Telemetry at launch.

/// Product analytics: PostHog in the app.
@MainActor
public protocol AnalyticsClient: AnyObject {
    func capture(_ event: String, properties: [String: TelemetryValue])
    /// Every event from now on, and the ones before, belong to `userID`.
    func identify(_ userID: String)
    /// Forget the user: later events go under a new anonymous id.
    func reset()
}

/// Crash reports: Sentry in the app.
@MainActor
public protocol CrashReporter: AnyObject {
    /// The user crash reports name: `nil` after sign-out.
    func setUser(_ userID: String?)
}

@MainActor
public final class Telemetry {

    /// The app's instance. Reports nothing until `install(_:)`.
    public private(set) static var shared = Telemetry(analytics: nil, crashes: nil, build: AppBuild(version: "", build: "", bundleID: ""))

    public static func install(_ telemetry: Telemetry) {
        shared = telemetry
    }

    private let analytics: AnalyticsClient?
    private let crashes: CrashReporter?
    private let build: AppBuild
    /// Who the clients were last told about.
    private var userID: String?
    /// In front since the last `app_opened`.
    private var isInFront = false

    public init(analytics: AnalyticsClient?, crashes: CrashReporter?, build: AppBuild) {
        self.analytics = analytics
        self.crashes = crashes
        self.build = build
    }

    /// Whether anything is reported at all.
    public var isEnabled: Bool {
        analytics != nil || crashes != nil
    }

    /// Send `event`, with the version and build every event carries.
    public func record(_ event: AppEvent) {
        guard let analytics else {
            return
        }
        let properties = event.properties.merging(commonProperties) { own, _ in own }
        analytics.capture(event.name, properties: properties)
    }

    /// The app came to the front. Only the first time, and the first after
    /// the background, is an `app_opened`: Control Center and the app
    /// switcher make it inactive without leaving.
    public func appBecameActive() {
        guard !isInFront else {
            return
        }
        isInFront = true
        record(.appOpened)
    }

    public func appEnteredBackground() {
        isInFront = false
    }

    /// Name the signed-in user: the account's id (a UUID), never an email.
    /// The same id again changes nothing.
    public func identify(userID: String) {
        guard UUID(uuidString: userID) != nil, userID != self.userID else {
            return
        }
        self.userID = userID
        analytics?.identify(userID)
        crashes?.setUser(userID)
    }

    /// Signed out, by choice or because the key was refused: nothing later
    /// is tied to the user who left.
    public func signedOut() {
        userID = nil
        analytics?.reset()
        crashes?.setUser(nil)
    }

    private var commonProperties: [String: TelemetryValue] {
        [
            "app_version": .string(build.version),
            "app_build": .string(build.build),
            // PostHog places nobody: no GeoIP from the request's address.
            "$geoip_disable": .bool(true),
        ]
    }
}
