import Foundation

// MARK: - Where reports go
//
// SplatCapture.xcconfig sets the PostHog key and host and the Sentry DSN;
// Info.plist hands them to the app under the keys below. An empty or
// unreadable value turns its client off.
//
// xcconfig reads `//` as a comment, so the host and DSN are written there
// without `https://`, which is added here:
//
//   POSTHOG_HOST = splat-3d.com/rx                 ──> https://splat-3d.com/rx
//   SENTRY_DSN   = <key>@o1.ingest.sentry.io/2     ──> https://<key>@o1.ingest.sentry.io/2
//
// A value cut at `//` ("https:") is refused, not guessed at.

/// The app's version and build, from its Info.plist.
public struct AppBuild: Equatable, Sendable {
    public let version: String
    public let build: String
    public let bundleID: String

    public init(version: String, build: String, bundleID: String) {
        self.version = version
        self.build = build
        self.bundleID = bundleID
    }

    public init(info: [String: Any]) {
        self.init(
            version: info["CFBundleShortVersionString"] as? String ?? "",
            build: info["CFBundleVersion"] as? String ?? "",
            bundleID: info["CFBundleIdentifier"] as? String ?? ""
        )
    }
}

/// Which API the app talks to.
public enum APIEnvironment: String, Sendable {
    case production
    case staging
}

public struct PostHogSettings: Equatable {
    public let projectKey: String
    public let host: URL
}

public struct SentrySettings: Equatable, Sendable {
    public let dsn: String
    /// `production` or `staging`, as the API the app talks to.
    public let environment: String
    /// `<bundle id>@<version>+<build>`, e.g. com.splat3d.SplatCapture@1.1.0+4.
    public let release: String
}

public struct TelemetryConfig: Equatable {

    public static let postHogKeyKey = "SplatPostHogKey"
    public static let postHogHostKey = "SplatPostHogHost"
    public static let sentryDSNKey = "SplatSentryDSN"

    private static let https = "https://"

    /// `nil`: no analytics.
    public let postHog: PostHogSettings?
    /// `nil`: no crash reports.
    public let sentry: SentrySettings?
    public let build: AppBuild

    /// Staging gets crash reports only: the one PostHog project is
    /// production's, and staging's accounts are other people's ids, as on
    /// the website (S3D-524).
    public init(info: [String: Any], environment: APIEnvironment) {
        build = AppBuild(info: info)

        let key = Self.value(info, Self.postHogKeyKey)
        let host = Self.url(Self.value(info, Self.postHogHostKey))
        if environment == .production, !key.isEmpty, let host {
            postHog = PostHogSettings(projectKey: key, host: host)
        } else {
            postHog = nil
        }

        if let dsn = Self.dsn(Self.value(info, Self.sentryDSNKey)) {
            sentry = SentrySettings(
                dsn: dsn,
                environment: environment.rawValue,
                release: "\(build.bundleID)@\(build.version)+\(build.build)"
            )
        } else {
            sentry = nil
        }
    }

    private static func value(_ info: [String: Any], _ key: String) -> String {
        (info[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// `host/path` or `https://host/path` as an https URL with a host.
    private static func url(_ value: String) -> URL? {
        guard !value.isEmpty else {
            return nil
        }
        let full: String
        if value.hasPrefix(https) {
            full = value
        } else if value.contains(":") {
            // "https:" cut short, another scheme, or a port: not ours.
            return nil
        } else {
            full = https + value
        }
        guard let url = URL(string: full), let host = url.host, !host.isEmpty else {
            return nil
        }
        return url
    }

    /// A DSN names its project's public key, host and project id.
    private static func dsn(_ value: String) -> String? {
        guard let url = url(value), url.user?.isEmpty == false, url.path.count > 1 else {
            return nil
        }
        return url.absoluteString
    }
}
