#if DEBUG
import SwiftUI
import Splat3D

// MARK: - Preview harness (Debug builds only)
//
// Shows one screen in a fixed state, so every state can be checked on the
// Simulator, which can't run ARKit, and on a phone without making a scene:
//
//   xcrun simctl launch <device> com.splat3d.SplatCapture -SplatPreviewState paused-connection
//
// Paused and failed states come from RunOutcome reading a made-up SDK error,
// so they show exactly the copy a real error would. Nothing here has an API
// client: no state reaches the API, and Release builds don't contain it.
//
// The pictures are public Splat3D scenes' thumbnails with no people in
// them: Saint Patrick's Cathedral (WelcomeScene, which the app ships) and
// Golden Gate Park Flowers (PreviewFlowers, a development asset that
// archives leave out). The camera and the viewer show the cathedral, since
// the Simulator draws neither. Dark mode is the Simulator's own setting
// (xcrun simctl ui <device> appearance dark); the preset is
// -scenePreset standard.

struct PreviewHarness: View {

    /// The `-SplatPreviewState` launch argument, if any.
    static var requested: String? {
        UserDefaults.standard.string(forKey: "SplatPreviewState")
    }

    /// Every state, in screenshot order. A state ending in
    /// `-accessibility` is the same state at accessibility size 3 (AX3; a
    /// message that scrolls starts at its middle; a list, at its top); one
    /// ending in `-bright` has a bright room behind the overlays instead of
    /// the picture, the hard case for glass. `viewer-info` opens the info
    /// sheet on a scene with every detail, and `viewer-info-legacy` on one
    /// from an API before 1.5.0; `viewer-info-full` is the sheet's whole
    /// list. `viewer-share` opens the share sheet on a link-only scene.
    static let states = [
        "signin", "signin-notice", "signin-no-lidar", "signin-accessibility",
        "home", "home-empty", "home-first-run", "home-no-lidar", "home-camera-off", "home-deleted",
        "home-low-credits", "home-monthly-limit", "home-queue-full", "account", "account-run-active",
        "home-captures", "home-accessibility", "home-captures-accessibility",
        "scanning", "scanning-fast", "scanning-done", "scanning-limited", "scanning-bright",
        "scanning-fast-accessibility",
        "saving", "uploading", "launching", "processing", "processing-unknown", "processing-offline",
        "processing-accessibility", "uploading-accessibility",
        "paused-connection", "paused-background", "paused-app-closed", "paused-not-created",
        "paused-credits", "paused-queue", "paused-quota", "paused-timeout",
        "failed-processing", "failed-upload-lost", "failed-cancelled", "failed-unusable",
        "complete", "complete-delete-error",
        "scenes", "scenes-empty", "scenes-error",
        "viewer-downloading", "viewer-undrawable", "viewer-no-spz", "viewer-orbit", "viewer-look",
        "viewer-orbit-accessibility", "viewer-orbit-bright",
        "viewer-share", "viewer-share-private", "viewer-share-accessibility",
        "viewer-info", "viewer-info-legacy", "viewer-info-full",
        "viewer-info-accessibility", "viewer-info-full-accessibility",
    ]

    let state: String

    private static let accessibilitySuffix = "-accessibility"
    private static let brightSuffix = "-bright"

    var body: some View {
        if state.hasSuffix(Self.accessibilitySuffix) {
            // A message that scrolls starts at its middle. Lists ignore the
            // anchor and start at the top.
            screen(String(state.dropLast(Self.accessibilitySuffix.count)))
                .dynamicTypeSize(.accessibility3)
                .defaultScrollAnchor(.center)
                .environment(\.previewBackdrop, .picture)
        } else if state.hasSuffix(Self.brightSuffix) {
            screen(String(state.dropLast(Self.brightSuffix.count)))
                .environment(\.previewBackdrop, .brightRoom)
        } else {
            screen(state)
                .environment(\.previewBackdrop, .picture)
        }
    }

    @ViewBuilder
    private func screen(_ state: String) -> some View {
        switch state {
        case let state where state.hasPrefix("signin"):
            SignInView(
                session: Self.session(state),
                notice: state == "signin-notice" ? AppAuth.signedOutNotice : nil,
                hasLiDAR: state != "signin-no-lidar"
            )
        case let state where state.hasPrefix("account"):
            AccountView(session: Self.session(state), runIsActive: state == "account-run-active")
        case let state where state.hasPrefix("scenes"):
            NavigationStack {
                RecentScenesView(model: RecentScenesModel(previewing: Self.scenesState(state), pictures: Self.pictures))
            }
        case "viewer-info-full":
            // The list alone, at full height, as the sheet's large detent
            // shows it: a screenshot can't drag the sheet up.
            SceneInfoSheet(scene: Self.scene, viewing: SceneViewerModel.format)
        case let state where state.hasPrefix("viewer"):
            NavigationStack {
                SceneViewerScreen(
                    scene: Self.viewerScene(state),
                    previewing: Self.viewerModel(state),
                    mode: state == "viewer-look" ? .look : .orbit,
                    presenting: Self.viewerSheet(state)
                )
            }
        default:
            let connectivity = Connectivity(previewOnline: !state.hasSuffix("offline") && state != "paused-connection")
            // A capture's own screen, as the start screen pushes it.
            let session = Self.session(state)
            if let run = Self.run(state) {
                NavigationStack {
                    RunScreen(
                        model: .preview(runs: [run]),
                        run: run,
                        connectivity: connectivity,
                        showsPurchaseLinks: session.showsPurchaseLinks,
                        onScanAgain: {}
                    )
                }
            } else {
                CaptureRoot(
                    model: Self.model(state),
                    scenes: RecentScenesModel(previewing: Self.homeScenes(state), pictures: Self.pictures),
                    connectivity: connectivity,
                    session: session,
                    credentials: nil
                )
            }
        }
    }

    // MARK: Made-up data

    private static let sceneID = "c576cc1255a3"
    private static let hour: TimeInterval = 60 * 60
    /// Relative to now, so ages read the same on any day.
    private static let created = Date().addingTimeInterval(-3 * hour)
    private static let megabyte: Int64 = 1_000_000
    private static let minute: TimeInterval = 60

    /// Public scenes' thumbnails with nobody in them.
    private static let cathedral = UIImage(named: "WelcomeScene")
    private static let flowers = UIImage(named: "PreviewFlowers")
    private static let flowersID = "83b6a0f93ce9"

    /// The real scenes' dates, from prod: Saint Patrick's created
    /// 2026-04-22 19:54:03 UTC, run 19:54:13 to 20:12:48; the flowers
    /// created 2026-07-03 16:06:04 UTC.
    private static let cathedralCreated = Date(timeIntervalSince1970: 1_776_887_643)
    private static let cathedralStarted = Date(timeIntervalSince1970: 1_776_887_653)
    private static let cathedralCompleted = Date(timeIntervalSince1970: 1_776_888_768)
    private static let flowersCreated = Date(timeIntervalSince1970: 1_783_094_764)

    /// Home's and Scenes' pictures, by scene ID.
    private static var pictures: [String: UIImage] {
        var pictures: [String: UIImage] = [:]
        pictures[sceneID] = cathedral
        pictures[flowersID] = flowers
        return pictures
    }

    /// The real scene, with every detail API 1.5.0 sends, as prod has it:
    /// an Ultra run of 8 min 13 s of training in 18 min 35 s. Public.
    private static let scene = SplatScene(
        id: sceneID,
        title: "Saint Patrick’s Cathedral",
        status: .complete,
        isPublic: true,
        visibility: .public,
        numGaussians: 4_347_831,
        viewerURL: URL(string: "https://splat-3d.com/tour/\(sceneID)"),
        createdAt: cathedralCreated,
        preset: .ultra,
        psnr: 29.89,
        trainingTime: 493.1,
        processingStartedAt: cathedralStarted,
        processingCompletedAt: cathedralCompleted,
        modelSizes: SplatScene.ModelSizes(spz: 37_951_861, sog: 30_040_692, ply: 472_001_478),
        psnrHoldout: 22.72,
        ssimHoldout: 0.8155
    )

    /// A public scene, second on Home.
    private static let flowerScene = SplatScene(
        id: flowersID,
        title: "Golden Gate Park Flowers",
        status: .complete,
        isPublic: true,
        visibility: .public,
        numGaussians: 3_345_364,
        viewerURL: URL(string: "https://splat-3d.com/tour/\(flowersID)"),
        createdAt: flowersCreated,
        preset: .standard
    )

    /// The scene, kept to its owner.
    private static let privateScene = SplatScene(
        id: sceneID,
        title: scene.title,
        status: .complete,
        visibility: .private,
        numGaussians: scene.numGaussians,
        viewerURL: scene.viewerURL,
        createdAt: cathedralCreated,
        preset: .ultra
    )

    /// The same scene as SDKs before the scene details decoded it, from an
    /// API before 1.5.0: no preset, times, sizes or quality metrics.
    private static let legacyScene = SplatScene(
        id: sceneID,
        title: scene.title,
        status: .complete,
        numGaussians: scene.numGaussians,
        viewerURL: scene.viewerURL,
        format: .sog,
        createdAt: cathedralCreated
    )

    private static func interruption(_ phase: SplatError.Interruption.Phase, _ underlying: Error) -> SplatError {
        .interrupted(SplatError.Interruption(sceneID: sceneID, phase: phase, idempotencyKey: "process-\(sceneID)", underlying: underlying))
    }

    private static func refusal(_ status: Int, _ code: String, _ message: String) -> SplatError.APIError {
        SplatError.APIError(statusCode: status, code: code, message: message)
    }

    /// The state RunOutcome gives a made-up error.
    private static func outcome(_ error: Error, sceneID: String? = sceneID, cancelledBy canceller: RunOutcome.Canceller = .app) -> RunState {
        switch RunOutcome(error, sceneID: sceneID, cancelledBy: canceller) {
        case .paused(let paused):
            return .paused(paused)
        case .failed(let failed):
            return .failed(failed)
        }
    }

    private static func model(_ state: String) -> CaptureModel {
        switch state {
        case "home-first-run":
            return .preview(.init(cameraAccess: .notDetermined))
        case "home-no-lidar":
            return .preview(.init(hasLiDAR: false))
        case "home-camera-off":
            return .preview(.init(cameraAccess: .denied))
        case "home-deleted":
            let model = CaptureModel.preview()
            model.notice = HomeNotice(title: "Scene deleted", detail: "\(scene.displayTitle) and its files are gone.", isError: false)
            return model
        case "home":
            // As the mock: one upload, one training.
            return .preview(runs: [
                .preview(.running(uploading), title: runTitle(minutesAgo: 0)),
                .preview(.running(processing), title: runTitle(minutesAgo: 43), thumbnail: flowers),
            ])
        case "home-captures":
            // One capture in each state, newest first.
            return .preview(runs: [
                .preview(.running(uploading), title: runTitle(minutesAgo: 0)),
                .preview(backgroundedUpload, title: runTitle(minutesAgo: 12)),
                .preview(.running(processing), title: runTitle(minutesAgo: 43), thumbnail: flowers),
                .preview(queueFull, title: runTitle(minutesAgo: 70)),
                .preview(outcome(SplatError.processingFailed("")), title: runTitle(minutesAgo: 95)),
                .preview(.complete(scene), title: scene.displayTitle, thumbnail: cathedral),
            ])
        case "scanning":
            return .preview(.init(scanning: (poses: 126, frames: 1_260, elapsed: 18, tracking: TrackingStatus(text: "Tracking well", quality: .good))))
        case "scanning-fast":
            return .preview(.init(scanning: (poses: 96, frames: 960, elapsed: 14, tracking: TrackingStatus(text: "Moving fast", quality: .limited, isTooFast: true))))
        case "scanning-done":
            // Past the minimum: the ring is full.
            return .preview(.init(scanning: (poses: 412, frames: 4_120, elapsed: 47, tracking: TrackingStatus(text: "Tracking well", quality: .good))))
        case "scanning-limited":
            return .preview(.init(scanning: (poses: 31, frames: 310, elapsed: 11, tracking: TrackingStatus(text: "Not enough detail", quality: .limited))))
        default:
            return .preview()
        }
    }

    /// A capture's title as the app makes it, from when it was taken.
    private static func runTitle(minutesAgo: Double) -> String {
        "Capture " + Date().addingTimeInterval(-minutesAgo * minute).formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }

    /// iOS stopped the upload the app was running in the background.
    private static var backgroundedUpload: RunState {
        outcome(interruption(.upload, CancellationError()), cancelledBy: .backgroundTimeExpiry)
    }

    private static let processing = RunProgress(step: .processing, sceneID: sceneID, status: .training, percent: 42, eta: 9 * minute, bytesSent: 112 * megabyte, bytesTotal: 112 * megabyte)
    private static let uploading = RunProgress(step: .uploading, sceneID: sceneID, bytesSent: 48 * megabyte, bytesTotal: 112 * megabyte)
    private static var queueFull: RunState {
        let queue = refusal(429, "queue_full", "You have 1 scene processing, and your plan allows 1 at once. Try again when one finishes.")
        return outcome(interruption(.launch, SplatError.rateLimited(queue)))
    }

    /// A capture's screen in a fixed state, or `nil` for a state of the
    /// start screen or the camera.
    private static func run(_ state: String) -> CaptureRun? {
        switch state {
        case "complete-delete-error":
            let run = CaptureRun.preview(.complete(scene))
            run.deleteError = "The Internet connection appears to be offline."
            return run
        case "processing", "processing-offline":
            return CaptureRun.preview(.running(processing), title: runTitle(minutesAgo: 43), preset: .standard, thumbnail: flowers)
        case "complete":
            return CaptureRun.preview(.complete(scene), title: scene.displayTitle, preset: .ultra, thumbnail: cathedral)
        default:
            return runState(state).map { CaptureRun.preview($0, title: runTitle(minutesAgo: 0), preset: .standard) }
        }
    }

    private static func runState(_ state: String) -> RunState? {
        switch state {
        case "saving":
            return .running(RunProgress(step: .saving))
        case "uploading":
            return .running(uploading)
        case "launching":
            return .running(RunProgress(step: .launching, sceneID: sceneID))
        case "processing", "processing-offline":
            return .running(processing)
        case "processing-unknown":
            return .running(RunProgress(step: .processing, sceneID: sceneID, status: SceneStatus(rawValue: "refining_mesh")))
        case "paused-connection":
            return outcome(interruption(.upload, SplatError.uploadFailed(URLError(.networkConnectionLost))))
        case "paused-background":
            return outcome(interruption(.wait, CancellationError()), cancelledBy: .backgroundTimeExpiry)
        case "paused-app-closed":
            return .paused(PausedRun(sceneID: sceneID, phase: nil, cause: .appClosed, interruption: nil))
        case "paused-not-created":
            return outcome(URLError(.notConnectedToInternet), sceneID: nil)
        case "paused-credits":
            let credits = refusal(402, "insufficient_credits", "Insufficient credits. Need 10 credits to process this scene.")
            return outcome(interruption(.launch, SplatError.requestFailed(credits)))
        case "paused-queue":
            return queueFull
        case "paused-quota":
            let quota = refusal(429, "quota_exceeded", "Monthly scene processing limit reached.")
            return outcome(interruption(.launch, SplatError.rateLimited(quota)))
        case "paused-timeout":
            return outcome(interruption(.wait, SplatError.timeout))
        case "failed-processing":
            return outcome(SplatError.processingFailed(""))
        case "failed-upload-lost":
            let missing = refusal(400, "source_missing", "Source file not found. Please try uploading again.")
            return outcome(SplatError.requestFailed(missing))
        case "failed-cancelled":
            return outcome(SplatError.cancelled)
        case "failed-unusable":
            let unusable = refusal(422, "source_unusable", "The uploaded file is empty.")
            return outcome(interruption(.launch, SplatError.requestFailed(unusable)))
        case "complete":
            return .complete(scene)
        default:
            return nil
        }
    }

    // MARK: Made-up account

    private static let account = Account(
        email: "demo@example.com",
        plan: "creator",
        creditBalance: 80,
        // The prices in packages/core's tier table.
        presets: [
            PresetCost(preset: .fast, credits: 10),
            PresetCost(preset: .standard, credits: 20),
            PresetCost(preset: .quality, credits: 40),
            PresetCost(preset: .ultra, credits: 70),
        ],
        running: 0,
        maxRunning: 2
    )

    private static func usage(created: Int) -> Usage {
        let limit = 10
        return Usage(
            period: "2026-11",
            scenesCreated: created,
            scenesProcessed: created,
            gpuSecondsUsed: 0,
            storageBytes: 0,
            limits: Usage.Limits(scenesCreated: limit, scenesProcessed: limit, gpuSeconds: 0, storageBytes: 0)
        )
    }

    /// The account a state is signed in as. Only the states that show an
    /// account, or sign-in, differ from the usual one.
    private static func session(_ state: String) -> AccountSession {
        let credentials = AccountSession.APICredentials(apiKey: "s3d_preview", apiURL: AppEnvironment.apiURL)
        switch state {
        case "signin", "signin-no-lidar":
            return AccountSession(previewing: .signedOut(notice: nil))
        case "signin-notice":
            return AccountSession(previewing: .signedOut(notice: AppAuth.signedOutNotice))
        case "home-low-credits":
            let low = Account(email: account.email, plan: account.plan, creditBalance: 4, presets: account.presets, running: 0, maxRunning: 2)
            return AccountSession(previewing: .signedIn(credentials), account: low, usage: usage(created: 3), showsPurchaseLinks: true)
        case "home-monthly-limit":
            return AccountSession(previewing: .signedIn(credentials), account: account, usage: usage(created: 10))
        case "home-queue-full":
            let busy = Account(email: account.email, plan: account.plan, creditBalance: 120, presets: account.presets, running: 2, maxRunning: 2)
            return AccountSession(previewing: .signedIn(credentials), account: busy, usage: usage(created: 3))
        default:
            return AccountSession(previewing: .signedIn(credentials), account: account, usage: usage(created: 3))
        }
    }

    private static func scenesState(_ state: String) -> RecentScenesModel.State {
        switch state {
        case "scenes-empty":
            return .loaded([])
        case "scenes-error":
            return .failed("The Internet connection appears to be offline.")
        default:
            let day: TimeInterval = 24 * 60 * 60
            return .loaded([
                SplatScene(id: "f0e1d2c3b4a5", title: "Kitchen counter", status: .training, processingPct: 42, createdAt: Date(), preset: .fast),
                scene,
                SplatScene(id: "0a9b8c7d6e5f", title: "Stairwell", status: .failed, createdAt: Date().addingTimeInterval(-2 * day), preset: .ultra),
                SplatScene(id: "5e4d3c2b1a0f", title: "Plant", status: .complete, numGaussians: 820_000, createdAt: Date().addingTimeInterval(-6 * day), preset: .quality),
                SplatScene(id: "9f8e7d6c5b4a", title: nil, status: .uploading, createdAt: Date().addingTimeInterval(-9 * day), preset: .fast),
                // From an API before 1.5.0: no preset.
                SplatScene(id: "3c2b1a0f9e8d", title: "Bike", status: .cancelled, createdAt: Date().addingTimeInterval(-12 * day)),
            ])
        }
    }

    /// Home's scenes: none in `home-empty`.
    private static func homeScenes(_ state: String) -> RecentScenesModel.State {
        guard state != "home-empty" else {
            return .loaded([])
        }
        return .loaded([scene, flowerScene])
    }

    private static func viewerScene(_ state: String) -> SplatScene {
        switch state {
        case "viewer-info-legacy":
            return legacyScene
        case "viewer-share-private":
            return privateScene
        default:
            return scene
        }
    }

    private static func viewerSheet(_ state: String) -> ViewerSheet? {
        if state.hasPrefix("viewer-info") {
            return .info
        }
        if state.hasPrefix("viewer-share") {
            return .share
        }
        return nil
    }

    private static func viewerModel(_ state: String) -> SceneViewerModel {
        switch state {
        case "viewer-downloading":
            return SceneViewerModel(previewing: .downloading(received: 12 * megabyte, expected: 41 * megabyte))
        case "viewer-no-spz":
            return SceneViewerModel(previewing: .failed(ViewerFailure(SplatError.notFound(refusal(404, "not_found", "No SPZ file available for this scene.")))))
        case "viewer-orbit", "viewer-look", "viewer-info", "viewer-info-legacy", "viewer-share", "viewer-share-private":
            // The controls, over a world with no file: the Simulator can't
            // draw one anyway.
            let file = FileManager.default.temporaryDirectory.appendingPathComponent("preview.spz")
            return SceneViewerModel(previewing: .showing(file: file, bytes: 41 * megabyte), worldReady: true)
        default:
            return SceneViewerModel(previewing: .undrawable(bytes: 41 * megabyte))
        }
    }
}

// MARK: - Backdrop

/// What a preview shows where the camera or the scene would be.
enum PreviewBackdrop {
    /// What the Simulator shows: nothing.
    case black
    /// A white wall with a window, the light picture glass must stay
    /// legible over.
    case brightRoom
    /// A scene's picture, standing in for the camera and the splats.
    case picture
}

/// The cathedral, filling the screen, where the camera or the scene would be.
struct PreviewPicture: View {
    var body: some View {
        Color.black
            .overlay {
                Image("WelcomeScene")
                    .resizable()
                    .scaledToFill()
            }
            .clipped()
            .ignoresSafeArea()
            .accessibilityHidden(true)
    }
}

extension EnvironmentValues {
    @Entry var previewBackdrop = PreviewBackdrop.black
}

/// A bright room in shapes: a white wall, a window full of sky behind where
/// the buttons sit, and a pale floor.
struct BrightRoom: View {

    private static let wall = [Color(white: 0.98), Color(white: 0.9)]
    private static let sky = [Color.white, Color(red: 0.82, green: 0.91, blue: 1)]
    private static let floor = Color(red: 0.87, green: 0.84, blue: 0.8)
    private static let frame = Color(white: 0.75)
    private static let floorShare: CGFloat = 0.12
    private static let windowSize = CGSize(width: 0.7, height: 0.45)
    /// The window's centre, as a share of the height from the top.
    private static let windowCenter: CGFloat = 0.62

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack(alignment: .bottom) {
                LinearGradient(colors: Self.wall, startPoint: .top, endPoint: .bottom)
                LinearGradient(colors: Self.sky, startPoint: .top, endPoint: .bottom)
                    .frame(width: size.width * Self.windowSize.width, height: size.height * Self.windowSize.height)
                    .border(Self.frame, width: 6)
                    .position(x: size.width / 2, y: size.height * Self.windowCenter)
                Self.floor
                    .frame(height: size.height * Self.floorShare)
            }
        }
        .ignoresSafeArea()
        .accessibilityHidden(true)
    }
}

#endif
