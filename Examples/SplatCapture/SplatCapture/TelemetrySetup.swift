import CaptureTelemetry
import Foundation
import PostHog
import Sentry
import Splat3D

// MARK: - Analytics and crash reports
//
// PostHog and Sentry behind the CaptureTelemetry package's two protocols,
// set up once at launch. What the events carry is decided in that package;
// this file turns off everything the vendors would collect on their own:
//
//   PostHog   our events only: no lifecycle events, screens, taps,
//             replays, surveys, flags, crashes or GeoIP; no locale or
//             time zone on events
//   Sentry    crashes only: no tracing, HTTP breadcrumbs or failed-request
//             events, no taps, hangs, screenshots or IP address; the user
//             is the account id and nothing else
//
// Nothing starts in the Simulator, in a preview, or without its key or DSN
// (SplatCapture.xcconfig). Staging builds send crash reports only.

enum TelemetrySetup {

    @MainActor
    static func start() {
        #if targetEnvironment(simulator)
        return
        #else
        #if DEBUG
        guard PreviewHarness.requested == nil else {
            return
        }
        #endif

        let config = TelemetryConfig(
            info: Bundle.main.infoDictionary ?? [:],
            environment: AppEnvironment.isStaging ? .staging : .production
        )
        Telemetry.install(Telemetry(
            analytics: config.postHog.map(PostHogAnalytics.init),
            crashes: config.sentry.map(SentryCrashes.init),
            build: config.build
        ))
        #endif
    }
}

// MARK: - PostHog

@MainActor
private final class PostHogAnalytics: AnalyticsClient {

    /// Properties posthog-ios adds to every event that say where the
    /// user is.
    private static let placeProperties = ["$timezone", "$locale"]

    init(_ settings: PostHogSettings) {
        let config = PostHogConfig(projectToken: settings.projectKey, host: settings.host.absoluteString)

        // Only the events Telemetry records.
        config.captureApplicationLifecycleEvents = false
        config.captureScreenViews = false
        config.captureElementInteractions = false
        config.captureSwiftUIElementInteractions = false
        config.rageClickConfig.enabled = false
        config.capturePushNotificationSubscriptions = false
        config.capturePushNotificationOpened = false
        config.enableSwizzling = false

        // Session replay, surveys (on by default) and crash capture exist
        // only when posthog-ios's package traits are on: Xcode 27 turns
        // them on, Xcode 26 builds without them. Off wherever they exist.
        // Crash capture stays off because Sentry reports crashes, and two
        // crash handlers would race.
        Self.turnOff("sessionReplay", in: config)
        Self.turnOff("surveys", in: config)
        Self.turnOff("autoCapture", in: config.errorTrackingConfig)

        // No feature flags, so no /flags requests.
        config.preloadFeatureFlags = false
        config.sendFeatureFlagEvent = false
        config.setDefaultPersonProperties = false

        config.disableGeoIp = true
        config.personProfiles = .identifiedOnly
        let placeProperties = Self.placeProperties
        config.setBeforeSend { event in
            for key in placeProperties {
                event.properties.removeValue(forKey: key)
            }
            return event
        }

        PostHogSDK.shared.setup(config)
    }

    /// Sets a Bool option to false if this build of posthog-ios has it,
    /// through its Objective-C setter: "surveys" calls setSurveys:.
    private static func turnOff(_ option: String, in object: NSObject) {
        let setter = NSSelectorFromString("set" + option.prefix(1).uppercased() + option.dropFirst() + ":")
        guard object.responds(to: setter) else {
            return
        }
        object.setValue(false, forKey: option)
    }

    func capture(_ event: String, properties: [String: TelemetryValue]) {
        PostHogSDK.shared.capture(event, properties: properties.mapValues(\.raw))
    }

    func identify(_ userID: String) {
        PostHogSDK.shared.identify(userID)
    }

    func reset() {
        PostHogSDK.shared.reset()
    }
}

// MARK: - Sentry

@MainActor
private final class SentryCrashes: CrashReporter {

    /// Breadcrumbs a crash report keeps: what the app and the device did.
    /// Taps, HTTP requests (presigned upload URLs) and logs are left out.
    private static let keptBreadcrumbs: Set<String> = ["app.lifecycle", "device.event", "device.orientation", "started"]
    /// Event context naming the user's locale and time zone.
    private static let placeContext = "culture"

    init(_ settings: SentrySettings) {
        // Copied out: Sentry calls these on its own threads.
        let keptBreadcrumbs = Self.keptBreadcrumbs
        let placeContext = Self.placeContext

        SentrySDK.start { options in
            options.dsn = settings.dsn
            options.releaseName = settings.release
            options.environment = settings.environment
            options.sendDefaultPii = false

            // Crashes and the sessions that count crash-free users; no
            // performance data.
            options.tracesSampleRate = nil
            options.enableAutoPerformanceTracing = false
            options.enableNetworkTracking = false
            options.tracePropagationTargets = []
            options.enableUserInteractionTracing = false
            options.enableAppHangTracking = false
            options.enableNetworkBreadcrumbs = false
            options.enableCaptureFailedRequests = false
            options.enableSwizzling = false
            options.attachScreenshot = false
            options.attachViewHierarchy = false

            options.beforeBreadcrumb = { breadcrumb in
                keptBreadcrumbs.contains(breadcrumb.category) ? breadcrumb : nil
            }
            options.beforeSend = { event in
                // The account id, set below, and nothing else about the user.
                event.user = event.user?.userId.map { User(userId: $0) }
                event.context?[placeContext] = nil
                return event
            }
        }
    }

    func setUser(_ userID: String?) {
        SentrySDK.setUser(userID.map { User(userId: $0) })
    }
}

// MARK: - From the app's errors

extension FailureStage {

    /// Where a run was when it stopped.
    init(_ step: RunProgress.Step) {
        switch step {
        case .saving, .uploading:
            self = .uploading
        case .launching:
            self = .launching
        case .processing:
            self = .processing
        }
    }
}

extension Import360 {

    /// What was imported: the kind and how many files, never their names.
    static func event(for source: ImportSource) -> AppEvent {
        switch source {
        case .video:
            return .imported360(kind: .video, files: 1)
        case .photos(let files):
            return .imported360(kind: .photos, files: files.count)
        case .zip:
            return .imported360(kind: .zip, files: 1)
        }
    }
}

enum TelemetryCode {

    /// The API's code where it gave one, else what kind of failure it was:
    /// never the message, which can quote a file or an address.
    static func of(_ error: Error) -> String {
        if case SplatError.interrupted(let interruption) = error {
            return of(interruption.underlying)
        }
        if let code = (error as? SplatError)?.apiError?.code {
            return code
        }
        switch error {
        case SplatError.unauthorized:
            return "unauthorized"
        case SplatError.notFound:
            return "not_found"
        case SplatError.rateLimited:
            return "rate_limited"
        case SplatError.requestFailed(let refusal):
            return "http_\(refusal.statusCode)"
        case SplatError.decodingError:
            return "decoding"
        case SplatError.uploadFailed(let cause):
            return cause is URLError ? "upload_connection" : "upload_failed"
        case SplatError.captureFailed:
            return "capture_failed"
        case SplatError.processingFailed:
            return "processing_failed"
        case SplatError.timeout:
            return "timeout"
        case SplatError.cancelled:
            return "cancelled"
        case SplatError.notStarted:
            return "not_started"
        case is URLError:
            return "connection"
        case is CancellationError:
            return "stopped"
        default:
            return Identifier.other
        }
    }
}
