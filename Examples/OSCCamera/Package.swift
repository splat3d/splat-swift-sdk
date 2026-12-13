// swift-tools-version: 5.10

import PackageDescription

// Lists and downloads clips from an Insta360 X6 over the camera's own Wi-Fi,
// through OSC, the HTTP API the camera serves. No Insta360 SDK: nothing of
// Insta360's ships. SplatCapture uses it to import a clip without a card
// reader; it is not a product of the Splat3D package.
let package = Package(
    name: "OSCCamera",
    platforms: [
        .iOS(.v16),
        .macOS(.v13),
    ],
    products: [
        .library(
            name: "OSCCamera",
            targets: ["OSCCamera"]
        ),
    ],
    targets: [
        .target(
            name: "OSCCamera"
        ),
        .testTarget(
            name: "OSCCameraTests",
            dependencies: ["OSCCamera"],
            resources: [.copy("Fixtures")]
        ),
    ]
)
