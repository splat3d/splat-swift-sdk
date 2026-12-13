// swift-tools-version: 5.9

import PackageDescription

// SplatCapture's "Moving fast" check: how fast the phone turns and moves,
// from ARKit's camera poses, and when that blurs the frames.
//
//   ARKit frame ──> CameraSample ──> PaceCheck ──> "Moving fast" on or off
//   (the app,                         (this package)
//    CaptureModel.swift)
//
// Plain Swift, without ARKit, so its tests run on Linux as well as macOS.
// It is the example app's alone: the Splat3D package never depends on it.
let package = Package(
    name: "CapturePace",
    platforms: [
        .iOS(.v17),
        .macOS(.v13),
    ],
    products: [
        .library(name: "CapturePace", targets: ["CapturePace"]),
    ],
    targets: [
        .target(name: "CapturePace"),
        .testTarget(name: "CapturePaceTests", dependencies: ["CapturePace"]),
    ]
)
