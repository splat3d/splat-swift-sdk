import Foundation
import XCTest
@testable import CaptureTelemetry

/// Records what Telemetry hands the vendors.
@MainActor
private final class StubAnalytics: AnalyticsClient {
    var events: [(name: String, properties: [String: TelemetryValue])] = []
    var identified: [String] = []
    var resets = 0

    func capture(_ event: String, properties: [String: TelemetryValue]) {
        events.append((event, properties))
    }

    func identify(_ userID: String) {
        identified.append(userID)
    }

    func reset() {
        resets += 1
    }
}

@MainActor
private final class StubCrashes: CrashReporter {
    var users: [String?] = []

    func setUser(_ userID: String?) {
        users.append(userID)
    }
}

/// On the main actor, as Telemetry is: each test is `@MainActor async`.
final class TelemetryTests: XCTestCase {

    private let build = AppBuild(version: "1.1.0", build: "4", bundleID: "com.splat3d.SplatCapture")
    private let userID = "6f1c2a7e-3b4d-4c5e-9f00-112233445566"

    @MainActor
    private func make() -> (Telemetry, StubAnalytics, StubCrashes) {
        let analytics = StubAnalytics()
        let crashes = StubCrashes()
        return (Telemetry(analytics: analytics, crashes: crashes, build: build), analytics, crashes)
    }

    // MARK: Events

    /// Each event's name and its own keys, as the PostHog dashboards read them.
    @MainActor
    func testEventNamesAndKeys() async {
        let expected: [(AppEvent, String, Set<String>)] = [
            (.appOpened, "app_opened", []),
            (.signedIn, "app_signed_in", []),
            (.captureStarted, "app_capture_started", []),
            (.captureFinished(preset: "standard", seconds: 42), "app_capture_finished", ["preset", "seconds"]),
            (.imported360(kind: .photos, files: 12), "app_360_imported", ["kind", "files"]),
            (.sceneLaunched(preset: "fast", source: .capture), "app_scene_launched", ["preset", "source"]),
            (.sceneReady(preset: "fast", source: .import360), "app_scene_ready", ["preset", "source"]),
            (.viewedIn3D, "app_scene_viewed", []),
            (.failed(stage: .uploading, code: "queue_full", resumes: true), "app_failed", ["stage", "code", "resumes"]),
        ]
        let common: Set<String> = ["app_version", "app_build", "$geoip_disable"]

        for (event, name, keys) in expected {
            let (telemetry, analytics, _) = make()
            telemetry.record(event)

            XCTAssertEqual(analytics.events.count, 1)
            XCTAssertEqual(analytics.events.first?.name, name)
            XCTAssertEqual(Set(analytics.events.first?.properties.keys ?? [:].keys), keys.union(common), name)
        }
    }

    @MainActor
    func testEveryEventCarriesVersionAndBuild() async {
        let (telemetry, analytics, _) = make()
        telemetry.record(.sceneLaunched(preset: "standard", source: .capture))

        let properties = analytics.events.first?.properties
        XCTAssertEqual(properties?["app_version"], .string("1.1.0"))
        XCTAssertEqual(properties?["app_build"], .string("4"))
        XCTAssertEqual(properties?["$geoip_disable"], .bool(true))
        XCTAssertEqual(properties?["preset"], .string("standard"))
        XCTAssertEqual(properties?["source"], .string("capture"))
    }

    @MainActor
    func testFailureProperties() async {
        let (telemetry, analytics, _) = make()
        telemetry.record(.failed(stage: .processing, code: "processing_failed", resumes: false))

        let properties = analytics.events.first?.properties
        XCTAssertEqual(properties?["stage"], .string("processing"))
        XCTAssertEqual(properties?["code"], .string("processing_failed"))
        XCTAssertEqual(properties?["resumes"], .bool(false))
    }

    /// Whatever a caller passes as a code or preset, no email, key, file
    /// name, path or message reaches an event.
    @MainActor
    func testNoPersonalDataInEvents() async {
        let key = "s3d_" + String(repeating: "a1", count: 16)
        let hostile = [
            "someone@example.com",
            key,
            "IMG_0042.insv",
            "/var/mobile/Containers/Data/capture.mp4",
            "Couldn't reach api.splat-3d.com",
            "Brooklyn, NY",
            String(repeating: "a", count: 41),
            "",
        ]
        let (telemetry, analytics, _) = make()
        for value in hostile {
            telemetry.record(.failed(stage: .launching, code: value, resumes: false))
            telemetry.record(.captureFinished(preset: value, seconds: 1))
            telemetry.record(.sceneReady(preset: value, source: .capture))
        }

        let strings = analytics.events.flatMap { event in
            event.properties.values.compactMap { value -> String? in
                guard case .string(let string) = value else {
                    return nil
                }
                return string
            }
        }
        XCTAssertFalse(strings.isEmpty)
        for string in strings {
            XCTAssertFalse(string.contains("@"), string)
            XCTAssertFalse(string.contains("/"), string)
            XCTAssertFalse(string.contains(" "), string)
            XCTAssertFalse(string.hasPrefix("s3d_"), string)
            XCTAssertFalse(hostile.contains(string), string)
        }
    }

    @MainActor
    func testIdentifierKeepsCodesAndPresets() async {
        for code in ["insufficient_credits", "queue_full", "http_503", "standard", "ultra"] {
            XCTAssertEqual(Identifier.clean(code), code)
        }
    }

    // MARK: Identity

    @MainActor
    func testIdentifyNamesTheUserToBoth() async {
        let (telemetry, analytics, crashes) = make()
        telemetry.identify(userID: userID)
        telemetry.identify(userID: userID)

        XCTAssertEqual(analytics.identified, [userID])
        XCTAssertEqual(crashes.users, [userID])
    }

    /// Only an account id is an id: an email never becomes one.
    @MainActor
    func testIdentifyRefusesAnythingButAnAccountID() async {
        let (telemetry, analytics, crashes) = make()
        telemetry.identify(userID: "someone@example.com")
        telemetry.identify(userID: "")

        XCTAssertEqual(analytics.identified, [])
        XCTAssertEqual(crashes.users, [])
    }

    @MainActor
    func testSignOutResetsIdentity() async {
        let (telemetry, analytics, crashes) = make()
        telemetry.identify(userID: userID)
        telemetry.signedOut()

        XCTAssertEqual(analytics.resets, 1)
        XCTAssertEqual(crashes.users, [userID, nil])

        // Signing in again, even as the same user, names them again.
        telemetry.identify(userID: userID)
        XCTAssertEqual(analytics.identified, [userID, userID])
    }

    // MARK: App opened

    @MainActor
    func testAppOpenedOncePerTripToTheFront() async {
        let (telemetry, analytics, _) = make()
        telemetry.appBecameActive()
        // Control Center, then back: still the same visit.
        telemetry.appBecameActive()
        telemetry.appEnteredBackground()
        telemetry.appBecameActive()

        XCTAssertEqual(analytics.events.map(\.name), ["app_opened", "app_opened"])
    }

    // MARK: Disabled

    @MainActor
    func testNoClientsReportNothingAndDontFail() async {
        let telemetry = Telemetry(analytics: nil, crashes: nil, build: build)
        telemetry.record(.appOpened)
        telemetry.identify(userID: userID)
        telemetry.signedOut()
        telemetry.appBecameActive()

        XCTAssertFalse(telemetry.isEnabled)
    }

    @MainActor
    func testSharedReportsNothingUntilInstalled() async {
        XCTAssertFalse(Telemetry.shared.isEnabled)
    }
}

final class TelemetryConfigTests: XCTestCase {

    private let dsnKey = "0123456789abcdef0123456789abcdef"

    private func info(key: String? = "phc_test", host: String? = "splat-3d.com/rx", dsn: String? = nil) -> [String: Any] {
        var info: [String: Any] = [
            "CFBundleShortVersionString": "1.1.0",
            "CFBundleVersion": "4",
            "CFBundleIdentifier": "com.splat3d.SplatCapture",
        ]
        info[TelemetryConfig.postHogKeyKey] = key
        info[TelemetryConfig.postHogHostKey] = host
        info[TelemetryConfig.sentryDSNKey] = dsn ?? "\(dsnKey)@o1.ingest.us.sentry.io/2"
        return info
    }

    @MainActor
    func testProductionReportsToBoth() async {
        let config = TelemetryConfig(info: info(), environment: .production)

        XCTAssertEqual(config.postHog?.projectKey, "phc_test")
        XCTAssertEqual(config.postHog?.host.absoluteString, "https://splat-3d.com/rx")
        XCTAssertEqual(config.sentry?.dsn, "https://\(dsnKey)@o1.ingest.us.sentry.io/2")
        XCTAssertEqual(config.sentry?.environment, "production")
        XCTAssertEqual(config.sentry?.release, "com.splat3d.SplatCapture@1.1.0+4")
    }

    /// The website keeps staging out of the one PostHog project; so does the app.
    @MainActor
    func testStagingSendsCrashReportsOnly() async {
        let config = TelemetryConfig(info: info(), environment: .staging)

        XCTAssertNil(config.postHog)
        XCTAssertEqual(config.sentry?.environment, "staging")
    }

    @MainActor
    func testEmptyValuesTurnEachClientOff() async {
        XCTAssertNil(TelemetryConfig(info: info(key: ""), environment: .production).postHog)
        XCTAssertNil(TelemetryConfig(info: info(key: "  "), environment: .production).postHog)
        XCTAssertNil(TelemetryConfig(info: info(host: ""), environment: .production).postHog)
        XCTAssertNil(TelemetryConfig(info: info(dsn: ""), environment: .production).sentry)

        let none = TelemetryConfig(info: [:], environment: .production)
        XCTAssertNil(none.postHog)
        XCTAssertNil(none.sentry)
    }

    /// Only analytics goes when the DSN is empty, and the other way round.
    @MainActor
    func testOneClientWithoutTheOther() async {
        let analyticsOnly = TelemetryConfig(info: info(dsn: ""), environment: .production)
        XCTAssertNotNil(analyticsOnly.postHog)
        XCTAssertNil(analyticsOnly.sentry)

        let crashesOnly = TelemetryConfig(info: info(key: ""), environment: .production)
        XCTAssertNil(crashesOnly.postHog)
        XCTAssertNotNil(crashesOnly.sentry)
    }

    /// xcconfig cuts `https://…` at the `//`: that value is refused.
    @MainActor
    func testValuesCutAtTheCommentAreRefused() async {
        XCTAssertNil(TelemetryConfig(info: info(host: "https:"), environment: .production).postHog)
        XCTAssertNil(TelemetryConfig(info: info(dsn: "https:"), environment: .production).sentry)
    }

    @MainActor
    func testAFullURLIsKept() async {
        let config = TelemetryConfig(
            info: info(host: "https://splat-3d.com/rx", dsn: "https://\(dsnKey)@o1.ingest.us.sentry.io/2"),
            environment: .production
        )

        XCTAssertEqual(config.postHog?.host.absoluteString, "https://splat-3d.com/rx")
        XCTAssertEqual(config.sentry?.dsn, "https://\(dsnKey)@o1.ingest.us.sentry.io/2")
    }

    @MainActor
    func testADSNNeedsKeyAndProject() async {
        XCTAssertNil(TelemetryConfig(info: info(dsn: "o1.ingest.us.sentry.io/2"), environment: .production).sentry)
        XCTAssertNil(TelemetryConfig(info: info(dsn: "\(dsnKey)@o1.ingest.us.sentry.io"), environment: .production).sentry)
    }

    @MainActor
    func testBuildComesFromInfoPlist() async {
        let build = AppBuild(info: info())

        XCTAssertEqual(build, AppBuild(version: "1.1.0", build: "4", bundleID: "com.splat3d.SplatCapture"))
    }
}
