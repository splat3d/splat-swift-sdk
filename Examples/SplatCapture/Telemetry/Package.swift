// swift-tools-version: 5.9

import PackageDescription

// SplatCapture's analytics and crash-report rules, without the vendors'
// SDKs: what each event is called and carries, and when identity resets.
//
//   CaptureTelemetry (this package) ── AnalyticsClient ──> PostHog   (the app,
//                                   └─ CrashReporter ───> Sentry     TelemetrySetup.swift)
//
// The tests plug in a stub instead. It is the example app's alone: the
// Splat3D package never depends on it, so apps built on the SDK get no
// analytics from us.
let package = Package(
    name: "CaptureTelemetry",
    platforms: [
        .iOS(.v17),
        .macOS(.v13),
    ],
    products: [
        .library(name: "CaptureTelemetry", targets: ["CaptureTelemetry"]),
    ],
    targets: [
        .target(name: "CaptureTelemetry"),
        .testTarget(name: "CaptureTelemetryTests", dependencies: ["CaptureTelemetry"]),
    ]
)
