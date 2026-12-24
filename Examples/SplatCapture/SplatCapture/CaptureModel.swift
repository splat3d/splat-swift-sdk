import SwiftUI
import ARKit
import AVFoundation
import CapturePace
import CaptureTelemetry
import Network
import Splat3D

// MARK: - Splat3D Integration: Captures, from scan to scene
//
// CaptureModel runs the camera and lists the captures on this phone. Each
// capture is a CaptureRun with its own client, folder and state, so a new
// scan can start while earlier captures upload or process:
//
//   Start ──> scanning ── Stop ──> a new CaptureRun, listed ──> Start again
//
// One CaptureRun:
//
//   running ──────────────> complete
//     │  ▲                    │
//     │  │ Resume             └─ Delete, or Done
//     ▼  │
//   paused   (SplatError.interrupted, or the app was killed)
//     │
//     an error no resume gets past ──> failed
//
// running is SplatClient.createAndProcess: create, upload, launch, wait. When
// it stops before the outcome is known it throws .interrupted, and Resume
// hands that to client.resume(_:), which never pays twice. The capture and
// scene ID are on disk (CaptureStore), so after the app is killed each run
// picks up by itself on the next launch, through
// client.resume(sceneID:preset:…). A run that had failed comes back failed.
//
// Leaving the app asks iOS for background time. When it runs out the run is
// cancelled, which the SDK reports as an interruption, and it resumes by
// itself when the app is back in front.
//
// The API processes only so many of an account's scenes at once, and refuses
// a launch past that with queue_full, before charging anything. A capture
// refused that way waits paused, and resumes when another one here finishes.

// MARK: - State

/// What the camera is doing.
enum ScanState {
    case idle
    case scanning
    /// SplatScanner is finishing the last scan's video. A new scan waits for
    /// it: the scanner records one video at a time.
    case finishing
}

/// Where one capture is, from saving to its scene.
enum RunState {
    case running(RunProgress)
    case paused(PausedRun)
    case failed(FailedRun)
    case complete(SplatScene)
}

/// How far a run has got.
struct RunProgress: Equatable {

    enum Step: Int, Comparable {
        /// SplatScanner is finishing the video file.
        case saving
        case uploading
        /// The video is up; the launch is on its way.
        case launching
        /// The API accepted the job and reports its stages.
        case processing

        static func < (lhs: Step, rhs: Step) -> Bool {
            lhs.rawValue < rhs.rawValue
        }
    }

    var step: Step
    var sceneID: String?
    var status: SceneStatus?
    var percent: Double?
    /// Seconds of processing left, as the API last estimated them.
    var eta: TimeInterval?
    var bytesSent: Int64 = 0
    var bytesTotal: Int64?
}

/// Whether the app may link to buying credits, which the App Store allows
/// only in the US storefront.
enum PurchaseLinks {
    case shown
    case hidden
}

/// A run that stopped before its outcome was known, and can resume.
struct PausedRun {

    enum Cause: Equatable {
        /// The network dropped.
        case connection
        /// iOS ended the app's background time.
        case backgrounded
        /// Found on launch: the app was killed mid-run.
        case appClosed
        case insufficientCredits
        /// The plan's limit on scenes processing at once.
        case queueFull
        case quotaExceeded
        /// The API refused this device's key: the app signs out.
        case keyRejected
        /// SplatClient stopped waiting; the job may still finish.
        case timedOut
        case other(String)
    }

    /// `nil` when the scene was never created: Resume uploads the capture.
    let sceneID: String?
    /// Where it stopped, when this run of the app saw it stop.
    let phase: SplatError.Interruption.Phase?
    let cause: Cause
    /// What client.resume(_:) continues; `nil` after a relaunch.
    let interruption: SplatError.Interruption?
}

/// A run that ended for good. Codable: CaptureStore keeps it, so a relaunch
/// comes back to this screen, not to Resume.
struct FailedRun: Codable, Equatable {

    enum Retry: String, Codable {
        /// Nothing to retry with: scan again.
        case impossible
        /// The video never landed, so the scene was never launched: upload the
        /// saved capture to a new scene and delete the old one.
        case uploadAgain
        /// The scene failed or is gone: process the saved capture as a new scene.
        case processAgain
    }

    /// What becomes of the scene when the capture is dropped.
    enum LeftoverScene: String, Codable {
        /// It stays in Scenes.
        case keep
        /// The API refused it before launching or charging anything, so it
        /// would sit in Scenes as Uploading: delete it, as Upload again does.
        case delete
    }

    let title: String
    let detail: String
    /// What was charged, when that is known.
    let charges: String?
    let sceneID: String?
    let retry: Retry
    var leftoverScene = LeftoverScene.keep

    /// The charges of a scene the pipeline couldn't build, which the API
    /// refunds.
    static let refunded = "The scene's credits are refunded."

    /// Processing was charged, then refunded.
    var wasRefunded: Bool {
        charges == Self.refunded
    }
}

/// A dismissible message on the start screen.
struct HomeNotice: Equatable {
    let title: String
    let detail: String
    /// `false` for an action that went through, such as a delete.
    var isError = true
}

/// ARKit's tracking quality, as a colored dot and text.
struct TrackingStatus: Equatable {

    enum Quality: Equatable {
        /// Green.
        case good
        /// Yellow: starting, too fast, too little detail.
        case limited
        /// Red.
        case lost
    }

    let text: String
    let quality: Quality
    /// The phone moves too fast, by ARKit or the pace check: the scan
    /// screen says Slow down.
    var isTooFast = false

    static let trackingWell = TrackingStatus(text: "Tracking well", quality: .good)
    static let movingFast = TrackingStatus(text: "Moving fast", quality: .limited, isTooFast: true)
}

// MARK: - Capture length
//
// The API refuses a video under 30 seconds with 422 source_unusable, before
// charging anything. Stopping sooner asks first, rather than uploading a
// capture the server would refuse:
//
//   Stop ──> stopAction(after: elapsed)
//              ├─ under the minimum ──> .ask     Keep recording | Discard scan
//              └─ the minimum or more ─> .upload  stop and upload, as always

enum CaptureLength {

    /// The API's minimum video length: MIN_VIDEO_SECONDS in the Splat3D
    /// repo's packages/core/src/preflight.ts.
    static let minimum: TimeInterval = 30

    /// "30 seconds", for copy that says how long to record.
    static let minimumText = "\(Int(minimum)) seconds"

    /// What Stop does.
    enum StopAction: Equatable {
        /// Long enough: stop, save and upload.
        case upload
        /// Too short for the API: ask to keep recording or discard the scan.
        case ask
    }

    /// What Stop does after `elapsed` seconds of recording: 29.9 asks,
    /// 30 uploads.
    static func stopAction(after elapsed: TimeInterval) -> StopAction {
        guard elapsed >= minimum else {
            return .ask
        }
        return .upload
    }
}

// MARK: - CaptureModel

@MainActor
final class CaptureModel: ObservableObject {

    @Published private(set) var scanState = ScanState.idle
    /// The captures on this phone, newest first. A complete one stays until
    /// Done; its scene stays in Scenes after.
    @Published private(set) var runs: [CaptureRun]
    @Published private(set) var cameraAccess: AVAuthorizationStatus
    @Published var notice: HomeNotice?

    // Scanning
    @Published private(set) var poseCount = 0
    @Published private(set) var frameCount = 0
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var tracking: TrackingStatus?
    #if DEBUG
    /// The pace check's numbers, on the scan screen while its limits are tuned.
    @Published private(set) var paceReading: PaceReading?
    #endif

    /// Capture needs LiDAR: SplatScanner records its mesh as points.
    let hasLiDAR: Bool
    /// A capture is on its way or waiting to resume: signing out would
    /// drop it.
    var hasActiveRun: Bool {
        runs.contains { $0.isActive }
    }

    /// Exposed so the scanning view can attach an ARSCNView to the session.
    var arSession: ARSession? { scanner.session }

    // MARK: - Splat3D Integration: Scanner Setup
    private let scanner = SplatScanner()
    private let library: CaptureLibrary
    /// The signed-in device's key, which each new run's client uses. `nil`
    /// in previews, which reach no API.
    private let credentials: AccountSession.APICredentials?
    /// The API refused the key (401): the app signs out.
    private let onKeyRejected: @MainActor () -> Void
    /// A capture's scene launched or stopped processing: credits and the
    /// scenes running may have moved, so the account's rules are read again.
    private let onAccountChanged: @MainActor () -> Void

    private var trackingTask: Task<Void, Never>?
    private var durationTimer: Timer?
    private var scanStart: Date?
    private var lastPoseTick = 0
    /// A run's key was refused while a scan was recording: the sign-out
    /// waits for the scan to stop.
    private var keyRejectedWhileScanning = false

    private let haptics = UIImpactFeedbackGenerator(style: .medium)
    /// "Moving fast" from the camera's motion, ARKit's own verdict included.
    private var paceCheck = PaceCheck()

    #if DEBUG
    private var isPreview = false
    /// The frame time the pace readout last changed.
    private var paceReadingTime: TimeInterval = 0
    #endif

    private static let posesPerTick = 5
    /// 30 times a second: the pace check measures the motion between the
    /// frames it sees.
    private static let trackingPollInterval: Duration = .milliseconds(33)
    #if DEBUG
    /// How often the pace readout changes: readable, and no redraw per frame.
    private static let paceReadingInterval: TimeInterval = 0.25
    #endif

    convenience init(
        credentials: AccountSession.APICredentials,
        onKeyRejected: @escaping @MainActor () -> Void,
        onAccountChanged: @escaping @MainActor () -> Void
    ) {
        let library = CaptureLibrary.live

        // A capture on disk means the app was killed mid-run: it resumes once
        // the app is active, unless the run had already failed, which shows
        // again as it was.
        let runs = library.load().map { kept in
            let state: RunState = kept.run.failure.map(RunState.failed)
                ?? .paused(PausedRun(sceneID: kept.run.sceneID, phase: nil, cause: .appClosed, interruption: nil))
            return CaptureRun(store: kept.store, run: kept.run, state: state, credentials: credentials)
        }

        self.init(
            hasLiDAR: ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh),
            cameraAccess: AVCaptureDevice.authorizationStatus(for: .video),
            library: library,
            runs: runs,
            credentials: credentials,
            onKeyRejected: onKeyRejected,
            onAccountChanged: onAccountChanged
        )
    }

    private init(
        hasLiDAR: Bool,
        cameraAccess: AVAuthorizationStatus,
        library: CaptureLibrary,
        runs: [CaptureRun],
        credentials: AccountSession.APICredentials?,
        onKeyRejected: @escaping @MainActor () -> Void,
        onAccountChanged: @escaping @MainActor () -> Void
    ) {
        self.hasLiDAR = hasLiDAR
        self.cameraAccess = cameraAccess
        self.library = library
        self.runs = runs
        self.credentials = credentials
        self.onKeyRejected = onKeyRejected
        self.onAccountChanged = onAccountChanged
        runs.forEach(watch)
    }

    // MARK: - App lifecycle

    /// The app is in front again: Settings may have changed camera access,
    /// and runs iOS stopped in the background, or the app was killed in,
    /// pick up.
    func appBecameActive() {
        #if DEBUG
        // A preview keeps the camera access and runs it was given.
        guard !isPreview else {
            return
        }
        #endif
        cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
        for run in runs {
            run.appBecameActive()
        }
    }

    /// The device is online again: runs the network stopped pick up, as the
    /// paused screen promises.
    func networkReturned() {
        for run in runs {
            run.networkReturned()
        }
    }

    // MARK: - Scanning

    func startScan() async {
        // The start screen explains each of these; the button is off for them.
        guard hasLiDAR, scanState == .idle else {
            return
        }
        if cameraAccess == .notDetermined {
            _ = await AVCaptureDevice.requestAccess(for: .video)
            cameraAccess = AVCaptureDevice.authorizationStatus(for: .video)
        }
        guard cameraAccess == .authorized else {
            return
        }

        notice = nil
        haptics.prepare()
        resetScanNumbers()
        scanner.onFrameCountUpdated = { [weak self] count in
            self?.posesCaptured(count)
        }

        do {
            // MARK: - Splat3D Integration: Start Capture
            // scanner.start() begins the ARKit session and video recording.
            // Access scanner.session to connect your own ARSCNView for preview.
            try await scanner.start()
        } catch {
            notice = HomeNotice(title: "Couldn't start scanning", detail: error.localizedDescription)
            Telemetry.shared.record(.failed(stage: .scanStart, code: TelemetryCode.of(error), resumes: false))
            return
        }

        scanState = .scanning
        Telemetry.shared.record(.captureStarted)
        // A hands-off scan touches nothing after Start, and Auto-Lock can be
        // 30 s (Low Power Mode): the API's minimum. A lock would interrupt
        // ARKit mid-scan, so keep the screen on until the scan ends.
        UIApplication.shared.isIdleTimerDisabled = true
        scanStart = Date()
        durationTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.tick()
            }
        }
        startTrackingMonitor()
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    /// Stop recording, and hand the capture to a new run, which keeps it on
    /// disk and sees it through. The start screen is back at once, listing
    /// the run; the next scan can start once the video is finished.
    func stopAndUpload(preset: ScenePreset) async {
        // After the capture is saved, so it resumes after the next sign-in.
        defer { signOutIfKeyRejected() }
        stopScanTimers()
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
        scanState = .finishing

        let now = Date()
        let store = library.newStore()
        let run = CaptureStore.Run(sceneID: nil, preset: preset, title: Self.title(for: now), createdAt: now)
        let newRun = add(store, run)

        let capture: CaptureResult
        do {
            // MARK: - Splat3D Integration: Stop
            // scanner.stop() finalizes the video and returns poses + video URL.
            capture = try await scanner.stop()
        } catch {
            scanState = .idle
            newRun.fail(FailedRun(title: "Recording failed", detail: error.localizedDescription, charges: "Nothing was sent or charged.", sceneID: nil, retry: .impossible))
            Telemetry.shared.record(.failed(stage: .recording, code: TelemetryCode.of(error), resumes: false))
            return
        }
        scanState = .idle

        do {
            try store.save(video: capture.videoURL, launch: .init(poses: capture.poses, lidarPoints: capture.lidarPoints), run: run)
        } catch {
            newRun.fail(FailedRun(title: "Couldn't save the capture", detail: error.localizedDescription, charges: "Nothing was sent or charged.", sceneID: nil, retry: .impossible))
            Telemetry.shared.record(.failed(stage: .recording, code: "save_failed", resumes: false))
            return
        }
        Telemetry.shared.record(.captureFinished(preset: preset.rawValue, seconds: Int(elapsed.rounded())))
        newRun.upload()
    }

    /// Upload 360° camera files picked in Files or shared to the app: one
    /// Insta360 .insv, a set of .insp photos (zipped here) or a zip. They are
    /// copied in first, so a relaunch resumes from the copy, then go up as a
    /// scan does, without poses, beside any capture already running.
    func importFiles(_ urls: [URL], preset: ScenePreset) async {
        guard !urls.isEmpty else {
            return
        }
        defer {
            Import360.removeInboxCopies(urls)
        }

        let source: ImportSource
        do {
            source = try Import360.source(for: urls)
        } catch let refusal as ImportRefusal {
            notice = HomeNotice(title: refusal.title, detail: refusal.detail)
            Telemetry.shared.record(.failed(stage: .importing, code: "import_refused", resumes: false))
            return
        } catch {
            notice = HomeNotice(title: "Couldn't import", detail: error.localizedDescription)
            Telemetry.shared.record(.failed(stage: .importing, code: TelemetryCode.of(error), resumes: false))
            return
        }

        notice = nil
        Telemetry.shared.record(Import360.event(for: source))
        let store = library.newStore()
        let run = CaptureStore.Run(
            sceneID: nil,
            preset: preset,
            title: Import360.title(for: source),
            createdAt: Date(),
            sourceName: Import360.keptName(for: source)
        )
        let newRun = add(store, run)

        // A clip is often gigabytes: copy it off the main actor.
        do {
            try await Task.detached(priority: .userInitiated) {
                try store.save(imported: source, run: run)
            }.value
        } catch {
            newRun.fail(FailedRun(title: "Couldn't copy the files", detail: error.localizedDescription, charges: "Nothing was sent or charged.", sceneID: nil, retry: .impossible))
            Telemetry.shared.record(.failed(stage: .importing, code: "copy_failed", resumes: false))
            return
        }
        newRun.upload()
    }

    /// Stop recording and throw the scan away: nothing is saved or sent.
    func cancelScan() async {
        defer { signOutIfKeyRejected() }
        stopScanTimers()
        // SplatScanner has no cancel: stop() finishes the video, then it goes.
        if let capture = try? await scanner.stop() {
            try? FileManager.default.removeItem(at: capture.videoURL)
        }
        scanState = .idle
    }

    // MARK: - Captures

    /// Forget a capture: its files go, and it leaves the list. A scene already
    /// created stays in Scenes, unless the API refused it before launching it.
    func discard(_ run: CaptureRun) {
        run.discard()
        remove(run)
    }

    /// Take a complete capture off the list. Its scene stays in Scenes.
    func close(_ run: CaptureRun) {
        remove(run)
    }

    /// Delete a complete capture's scene, and say so on the start screen.
    /// - Returns: whether it was deleted; if not, the run says why.
    func deleteScene(of run: CaptureRun) async -> Bool {
        guard case .complete(let scene) = run.state, await run.deleteCompletedScene() else {
            return false
        }
        remove(run)
        notice = HomeNotice(title: "Scene deleted", detail: "\(scene.displayTitle) and its files are gone.", isError: false)
        return true
    }

    /// A new capture at the top of the list, saving.
    private func add(_ store: CaptureStore, _ run: CaptureStore.Run) -> CaptureRun {
        let newRun = CaptureRun(store: store, run: run, state: .running(RunProgress(step: .saving)), credentials: credentials)
        watch(newRun)
        runs.insert(newRun, at: 0)
        return newRun
    }

    private func remove(_ run: CaptureRun) {
        runs.removeAll { $0 === run }
    }

    private func watch(_ run: CaptureRun) {
        run.onSlotFreed = { [weak self] in
            self?.resumeQueued()
            self?.onAccountChanged()
        }
        run.onLaunched = { [weak self] in
            self?.onAccountChanged()
        }
        run.onKeyRejected = { [weak self] in
            self?.keyRejected()
        }
    }

    /// A run's key was refused (401). Signing out closes the camera, so a
    /// scan under way finishes first.
    ///
    ///   idle ─────────────────> sign out now
    ///   scanning, finishing ──> sign out once Stop has saved the capture
    ///                           (or Cancel has dropped it)
    private func keyRejected() {
        guard scanState == .idle else {
            keyRejectedWhileScanning = true
            return
        }
        onKeyRejected()
    }

    /// The scan is over: a key refused during it signs out now.
    private func signOutIfKeyRejected() {
        guard keyRejectedWhileScanning else {
            return
        }
        keyRejectedWhileScanning = false
        onKeyRejected()
    }

    /// A scene stopped processing, which frees one of the account's slots:
    /// the oldest capture the API refused with queue_full tries again.
    private func resumeQueued() {
        // Newest first, so the last is the oldest.
        runs.last { $0.isWaitingForSlot }?.resume()
    }

    // MARK: - Scanning helpers

    private func posesCaptured(_ count: Int) {
        poseCount = count
        frameCount = scanner.totalFrameCount
        // A haptic tick every few poses.
        if count > lastPoseTick, count % Self.posesPerTick == 0 {
            haptics.impactOccurred(intensity: 0.7)
            lastPoseTick = count
        }
    }

    private func tick() {
        guard let scanStart else {
            return
        }
        elapsed = Date().timeIntervalSince(scanStart)
        frameCount = scanner.totalFrameCount
    }

    private func resetScanNumbers() {
        lastPoseTick = 0
        poseCount = 0
        frameCount = 0
        elapsed = 0
        tracking = nil
        paceCheck.reset()
        #if DEBUG
        paceReading = nil
        paceReadingTime = 0
        #endif
    }

    private func stopScanTimers() {
        UIApplication.shared.isIdleTimerDisabled = false
        durationTimer?.invalidate()
        durationTimer = nil
        trackingTask?.cancel()
        trackingTask = nil
    }

    private func startTrackingMonitor() {
        trackingTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, self.scanState == .scanning else {
                    return
                }
                if let frame = self.scanner.session?.currentFrame {
                    self.track(frame)
                }
                try? await Task.sleep(for: Self.trackingPollInterval)
            }
        }
    }

    /// The chip for `frame`. While ARKit trusts its poses, the pace check
    /// decides "Moving fast", ARKit's excessive motion being one input;
    /// otherwise ARKit's state shows as it is.
    private func track(_ frame: ARFrame) {
        let camera = frame.camera

        guard let arkit = Self.motion(of: camera.trackingState) else {
            paceCheck.reset()
            show(status(of: camera.trackingState))
            return
        }

        let sample = CameraSample(
            time: frame.timestamp,
            transform: camera.transform.columns,
            exposure: camera.exposureDuration,
            focalLength: camera.intrinsics.columns.0.x,
            arkit: arkit
        )
        // Once as it starts, not on every poll.
        if paceCheck.add(sample) == .started {
            haptics.impactOccurred(intensity: 0.8)
        }
        show(paceCheck.isMovingFast ? .movingFast : .trackingWell)

        #if DEBUG
        showReading(at: frame.timestamp)
        #endif
    }

    /// ARKit's verdict on the motion, when it trusts its poses.
    private static func motion(of state: ARCamera.TrackingState) -> ARKitMotion? {
        switch state {
        case .normal:
            return .fine
        case .limited(.excessiveMotion):
            return .excessive
        default:
            return nil
        }
    }

    /// Publish `status` only when it changes: it is polled 30 times a second.
    private func show(_ status: TrackingStatus) {
        if tracking != status {
            tracking = status
        }
    }

    #if DEBUG
    private func showReading(at time: TimeInterval) {
        guard time - paceReadingTime >= Self.paceReadingInterval else {
            return
        }
        paceReading = paceCheck.reading
        paceReadingTime = time
    }
    #endif

    private func status(of state: ARCamera.TrackingState) -> TrackingStatus {
        switch state {
        case .normal:
            return .trackingWell
        case .notAvailable:
            return TrackingStatus(text: "Tracking lost", quality: .lost)
        case .limited(let reason):
            switch reason {
            case .initializing:
                return TrackingStatus(text: "Starting up…", quality: .limited)
            case .excessiveMotion:
                return .movingFast
            case .insufficientFeatures:
                return TrackingStatus(text: "Needs more detail", quality: .limited)
            case .relocalizing:
                return TrackingStatus(text: "Relocalizing…", quality: .limited)
            @unknown default:
                return TrackingStatus(text: "Limited tracking", quality: .limited)
            }
        }
    }

    /// "Capture Dec 5 at 3:41 PM", in English: one line on Home.
    private static func title(for date: Date) -> String {
        "Capture " + date.formatted(.dateTime.month(.abbreviated).day().hour().minute())
    }
}

// MARK: - CaptureRun

/// One capture, from the saved file to its scene. Each has its own client,
/// so the upload bytes it shows are its own, and its own folder, so it
/// resumes after a relaunch.
@MainActor
final class CaptureRun: ObservableObject, Identifiable {

    /// The capture's folder name.
    let id: String
    let title: String
    /// The preset, which the capture's screen shows and analytics reports.
    let preset: ScenePreset
    /// The source, as analytics reports the scene.
    private let source: SceneSource

    @Published private(set) var state: RunState
    /// The scene's thumbnail, once the API has one.
    @Published private(set) var thumbnail: UIImage?
    @Published private(set) var isDeleting = false
    /// Why the last delete failed, shown on the complete screen.
    @Published var deleteError: String?

    /// Called when this run's scene stops processing, complete or failed.
    var onSlotFreed: (() -> Void)?
    /// Called when the API accepted this run's launch: it was charged.
    var onLaunched: (() -> Void)?
    /// Called when the API refuses the key (401): the app signs out.
    var onKeyRejected: (() -> Void)?

    // MARK: - Splat3D Integration: Client Setup
    private let client: SplatClient?
    /// The client's session, which keeps its delegate until it is ended.
    private let session: URLSession?
    /// Watches the client's session, for the upload's bytes.
    private let transfers: TransferWatcher
    private let store: CaptureStore

    private var runTask: Task<Void, Never>?
    /// Bumped by every run and by discarding, so a cancelled run that ends
    /// after another started (or after a discard) changes nothing.
    private var runGeneration = 0
    private var uploadWatch: Task<Void, Never>?
    private var thumbnailTask: Task<Void, Never>?
    private var isLoadingThumbnail = false
    /// The status the last thumbnail attempt was made at.
    private var thumbnailTriedAt: SceneStatus?
    /// When the time left was last asked for.
    private var estimateAskedAt: Date?

    /// The run's scene, from the moment the API created it.
    private var sceneID: String?
    private var backgroundTask = UIBackgroundTaskIdentifier.invalid
    /// Who cancels the running task, if it is cancelled.
    private var canceller = RunOutcome.Canceller.app

    private static let uploadPollInterval: Duration = .milliseconds(250)
    /// How often a processing run asks for its time left: the SDK's progress
    /// callback carries only the status and percent.
    private static let estimateInterval: TimeInterval = 30
    /// createAndProcess reports .uploading at 0% before the upload and 100% after.
    private static let uploadStarted: Double = 0
    private static let uploadFinished: Double = 100

    /// A run with a client of its own, on a session of its own, with the
    /// signed-in device's key. No credentials (a preview) means no client.
    convenience init(store: CaptureStore, run: CaptureStore.Run, state: RunState, credentials: AccountSession.APICredentials?) {
        let transfers = TransferWatcher()
        let session = URLSession(configuration: .default, delegate: transfers, delegateQueue: nil)
        self.init(
            client: credentials.map { SplatClient(apiKey: $0.apiKey, baseURL: $0.apiURL, session: session) },
            session: session,
            transfers: transfers,
            store: store,
            run: run,
            state: state
        )
    }

    private init(
        client: SplatClient?,
        session: URLSession?,
        transfers: TransferWatcher,
        store: CaptureStore,
        run: CaptureStore.Run,
        state: RunState
    ) {
        self.id = store.directory.lastPathComponent
        self.title = run.title
        self.preset = run.preset
        // Only an imported 360° file is kept under its own name.
        self.source = run.sourceName == nil ? .capture : .import360
        self.client = client
        self.session = session
        self.transfers = transfers
        self.store = store
        self.state = state
        if case .paused(let paused) = state {
            sceneID = paused.sceneID
        }
    }

    deinit {
        // Tasks already sent finish; the session then lets go of its delegate.
        session?.finishTasksAndInvalidate()
    }

    /// Running or paused: it still has somewhere to go.
    var isActive: Bool {
        switch state {
        case .running, .paused:
            return true
        case .failed, .complete:
            return false
        }
    }

    /// Paused by queue_full: the account had as many scenes processing as
    /// its plan allows.
    var isWaitingForSlot: Bool {
        guard case .paused(let paused) = state, case .queueFull = paused.cause else {
            return false
        }
        return true
    }

    // MARK: - App lifecycle

    /// The app is in front again: a run iOS stopped in the background, or
    /// the app was killed in, picks up.
    func appBecameActive() {
        guard case .paused(let paused) = state, paused.cause == .backgrounded || paused.cause == .appClosed else {
            return
        }
        resume()
    }

    /// The device is online again: a run the network stopped picks up.
    func networkReturned() {
        guard case .paused(let paused) = state, paused.cause == .connection else {
            return
        }
        resume()
    }

    // MARK: - Running

    /// Create a scene for the saved capture and see it through.
    func upload() {
        guard let run = store.loadRun(), let launch = try? store.loadLaunch() else {
            fail(Self.captureUnreadable(sceneID: nil))
            return
        }
        sceneID = nil
        // A new run: no scene yet, and no failure to come back to.
        try? store.saveSceneID(nil)
        try? store.saveFailure(nil)

        perform(from: RunProgress(step: .uploading)) { [weak self] client in
            guard let self else {
                throw CancellationError()
            }
            return try await self.uploadAndProcess(run, launch, with: client)
        }
    }

    private func uploadAndProcess(_ run: CaptureStore.Run, _ launch: CaptureStore.Launch, with client: SplatClient) async throws -> SplatScene {
        // MARK: - Splat3D Integration: Upload and process
        // createAndProcess creates the scene, uploads the video, launches
        // processing and polls until it finishes. The poses and points
        // come back from disk, so a resume after a relaunch sends exactly
        // the same launch.
        try await client.createAndProcess(
            videoURL: store.sourceURL(for: run),
            title: run.title,
            preset: run.preset.params,
            arkitPoses: launch.poses,
            lidarPoints: launch.lidarPoints,
            onProgress: { [weak self] status, percent in
                self?.report(status, percent)
            },
            onSceneCreated: { [weak self] id in
                self?.sceneCreated(id)
            }
        )
    }

    /// Continue a paused run without paying twice.
    func resume() {
        guard case .paused(let paused) = state else {
            return
        }

        // MARK: - Splat3D Integration: Resume
        // In this run of the app, the interruption carries the exact request,
        // upload URL included.
        if let interruption = paused.interruption {
            let progress = RunProgress(step: Self.step(resuming: interruption.phase), sceneID: interruption.sceneID)
            perform(from: progress) { [weak self] client in
                guard let self else {
                    throw CancellationError()
                }
                return try await self.resumeOrUpload(interruption.sceneID, with: client) {
                    try await client.resume(interruption) { [weak self] status, percent in
                        self?.report(status, percent)
                    }
                }
            }
            return
        }

        // The scene was never created: start it from the saved capture.
        guard let sceneID = paused.sceneID else {
            upload()
            return
        }

        // After a relaunch, rebuild the launch from disk. resume(sceneID:…)
        // replays a launch that went through, and can't upload: a video that
        // never landed ends in source_missing, before anything is charged.
        guard let run = store.loadRun(), let launch = try? store.loadLaunch() else {
            fail(Self.captureUnreadable(sceneID: sceneID))
            return
        }
        perform(from: RunProgress(step: .launching, sceneID: sceneID)) { [weak self] client in
            guard let self else {
                throw CancellationError()
            }
            return try await self.resumeOrUpload(sceneID, with: client) {
                try await client.resume(
                    sceneID: sceneID,
                    preset: run.preset.params,
                    arkitPoses: launch.poses,
                    lidarPoints: launch.lidarPoints
                ) { [weak self] status, percent in
                    self?.report(status, percent)
                }
            }
        }
    }

    /// Run a resume of `sceneID`. If it finds that the video never reached
    /// the scene, which the API says before charging anything, the scene is
    /// deleted and the saved capture goes up to a new one, as Upload again
    /// does. That happens after a relaunch: the upload URL is gone, so resume
    /// can't upload, even once the network is back.
    private func resumeOrUpload(_ sceneID: String, with client: SplatClient, _ resume: () async throws -> SplatScene) async throws -> SplatScene {
        do {
            return try await resume()
        } catch {
            // A cancelled run stops on the error itself: a discard ignores it,
            // and when background time ran out the failed screen offers
            // Upload again for this scene.
            guard !Task.isCancelled, Self.videoNeverLanded(error, sceneID: sceneID) else {
                throw error
            }
            guard let run = store.loadRun(), let launch = try? store.loadLaunch() else {
                throw error
            }
            deleteUnlaunched(sceneID)
            forgetScene()
            return try await uploadAndProcess(run, launch, with: client)
        }
    }

    /// Whether a run stopped because its video never reached the scene, so
    /// the launch was refused before anything was charged.
    private static func videoNeverLanded(_ error: Error, sceneID: String) -> Bool {
        guard case .failed(let failed) = RunOutcome(error, sceneID: sceneID, cancelledBy: .app) else {
            return false
        }
        return failed.retry == .uploadAgain
    }

    /// Drop the running scene, before its capture goes up to a new one.
    private func forgetScene() {
        sceneID = nil
        try? store.saveSceneID(nil)
        updateProgress { $0 = RunProgress(step: .uploading) }
    }

    /// The video never reached the scene: delete it, and upload the saved
    /// capture to a new one. Nothing was charged for the old scene.
    func uploadAgain() {
        if case .failed(let failed) = state, let oldScene = failed.sceneID {
            deleteUnlaunched(oldScene)
        }
        upload()
    }

    /// Process the saved capture again, as a new scene that is charged.
    func processAgain() {
        upload()
    }

    /// Stop and forget the capture's files. A scene already created stays in
    /// Scenes, unless the API refused it before launching it.
    func discard() {
        if case .failed(let failed) = state, failed.leftoverScene == .delete, let scene = failed.sceneID {
            deleteUnlaunched(scene)
        }
        runGeneration += 1
        runTask?.cancel()
        uploadWatch?.cancel()
        thumbnailTask?.cancel()
        endBackgroundTime()
        store.clear()
    }

    /// Delete a scene the API never launched, so nothing was charged for it.
    /// Best effort: if it fails, the scene stays in Scenes as Uploading.
    private func deleteUnlaunched(_ sceneID: String) {
        // Holds this run until the delete is done: its deinit ends the
        // client's session.
        Task {
            try? await self.client?.deleteScene(id: sceneID)
        }
    }

    /// Run one SDK call to its outcome, with background time while it runs.
    private func perform(from progress: RunProgress, _ operation: @escaping @MainActor (SplatClient) async throws -> SplatScene) {
        guard let client else {
            // A preview's run: it reaches no API.
            return
        }

        runGeneration += 1
        let generation = runGeneration
        runTask?.cancel()
        canceller = .app
        thumbnail = nil
        thumbnailTriedAt = nil
        estimateAskedAt = nil
        state = .running(progress)
        beginBackgroundTime()
        watchUpload()

        runTask = Task { [weak self] in
            do {
                let scene = try await operation(client)
                guard let self, self.runGeneration == generation else {
                    return
                }
                self.finish(scene)
            } catch {
                guard let self, self.runGeneration == generation else {
                    return
                }
                self.stop(with: error)
            }
        }
    }

    private func sceneCreated(_ id: String) {
        sceneID = id
        try? store.saveSceneID(id)
        updateProgress { $0.sceneID = id }
    }

    /// A progress callback from the SDK.
    private func report(_ status: SceneStatus, _ percent: Double?) {
        let wasProcessing = isProcessing
        updateProgress { progress in
            guard status == .uploading else {
                progress.step = .processing
                progress.status = status
                progress.percent = percent
                return
            }
            // createAndProcess and resume bracket an upload with 0% and 100%.
            // A poll can also read .uploading just after a launch: that
            // changes nothing.
            if percent == Self.uploadStarted {
                progress.step = .uploading
            } else if percent == Self.uploadFinished {
                progress.step = max(progress.step, .launching)
            }
        }
        // The first status after a launch: the scene was charged.
        if !wasProcessing, isProcessing {
            onLaunched?()
            Telemetry.shared.record(.sceneLaunched(preset: preset.rawValue, source: source))
        }
        loadThumbnail(after: status)
        refreshEstimate()
    }

    /// Ask for the scene's time left, at most every estimateInterval while
    /// it processes. A failed ask leaves the last estimate.
    private func refreshEstimate() {
        guard isProcessing, let client, let sceneID else {
            return
        }
        if let asked = estimateAskedAt, Date().timeIntervalSince(asked) < Self.estimateInterval {
            return
        }
        estimateAskedAt = Date()
        let generation = runGeneration
        Task { [weak self] in
            // MARK: - Splat3D Integration: Time left
            // getScene reads estimatedTimeRemaining (eta_seconds).
            guard let scene = try? await client.getScene(id: sceneID) else {
                return
            }
            // Only for the run that asked, still processing the same scene.
            guard let self, self.runGeneration == generation, self.sceneID == sceneID else {
                return
            }
            self.updateProgress { $0.eta = scene.estimatedTimeRemaining }
        }
    }

    private func updateProgress(_ change: (inout RunProgress) -> Void) {
        guard case .running(var progress) = state else {
            return
        }
        change(&progress)
        state = .running(progress)
    }

    /// Copy the upload's bytes into the progress while it runs.
    private func watchUpload() {
        uploadWatch?.cancel()
        uploadWatch = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, case .running(let progress) = self.state else {
                    return
                }
                if progress.step == .uploading, let bytes = self.transfers.bytes {
                    self.updateProgress {
                        $0.bytesSent = bytes.sent
                        $0.bytesTotal = bytes.expectedToSend
                    }
                }
                try? await Task.sleep(for: Self.uploadPollInterval)
            }
        }
    }

    /// Whether the scene is processing, so it holds one of the account's
    /// slots.
    private var isProcessing: Bool {
        guard case .running(let progress) = state else {
            return false
        }
        return progress.step == .processing
    }

    private func finish(_ scene: SplatScene) {
        endBackgroundTime()
        uploadWatch?.cancel()
        store.clear()
        sceneID = scene.id
        state = .complete(scene)
        loadThumbnail(for: scene.id)
        UINotificationFeedbackGenerator().notificationOccurred(.success)
        Telemetry.shared.record(.sceneReady(preset: preset.rawValue, source: source))
        onSlotFreed?()
    }

    private func stop(with error: Error) {
        endBackgroundTime()
        uploadWatch?.cancel()

        let outcome = RunOutcome(error, sceneID: sceneID, cancelledBy: canceller)
        reportStop(error, outcome)

        switch outcome {
        case .paused(let paused):
            state = .paused(paused)
            // The capture stays on disk, and resumes after the next sign-in.
            if paused.cause == .keyRejected {
                onKeyRejected?()
                return
            }
            // Background time ran out, and the app is already back in front.
            if paused.cause == .backgrounded, UIApplication.shared.applicationState == .active {
                resume()
                return
            }
        case .failed(let failed):
            fail(failed)
            return
        }
        UINotificationFeedbackGenerator().notificationOccurred(.error)
    }

    /// Tell analytics where the run stopped and why.
    private func reportStop(_ error: Error, _ outcome: RunOutcome) {
        guard case .running(let progress) = state else {
            return
        }
        let resumes: Bool
        if case .paused = outcome {
            resumes = true
        } else {
            resumes = false
        }
        Telemetry.shared.record(.failed(stage: FailureStage(progress.step), code: TelemetryCode.of(error), resumes: resumes))
    }

    /// End the run for good, e.g. when its recording or copy failed.
    func fail(_ failed: FailedRun) {
        let freesSlot = isProcessing
        state = .failed(failed)
        // Kept with the capture, which Upload again and Process again still
        // need: a relaunch shows this screen, not "A capture is waiting".
        try? store.saveFailure(failed)
        UINotificationFeedbackGenerator().notificationOccurred(.error)
        if freesSlot {
            onSlotFreed?()
        }
    }

    // MARK: - Background time

    /// Ask iOS to keep the app running for a while after it leaves the screen.
    private func beginBackgroundTime() {
        guard backgroundTask == .invalid else {
            return
        }
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Splat3D capture") { [weak self] in
            // iOS calls this on the main thread, just before suspending.
            MainActor.assumeIsolated {
                self?.backgroundTimeExpired()
            }
        }
    }

    private func backgroundTimeExpired() {
        canceller = .backgroundTimeExpiry
        runTask?.cancel()
        endBackgroundTime()
    }

    private func endBackgroundTime() {
        guard backgroundTask != .invalid else {
            return
        }
        UIApplication.shared.endBackgroundTask(backgroundTask)
        backgroundTask = .invalid
    }

    // MARK: - Thumbnail

    /// Try for a thumbnail once processing is under way: the pipeline makes
    /// one early. A missing one answers 404, so each new status tries again,
    /// once.
    private func loadThumbnail(after status: SceneStatus) {
        guard thumbnail == nil, status != .uploading, status != thumbnailTriedAt, let sceneID else {
            return
        }
        thumbnailTriedAt = status
        loadThumbnail(for: sceneID)
    }

    /// One request at a time; a failed one leaves the next status to try.
    private func loadThumbnail(for sceneID: String) {
        guard let client, thumbnail == nil, !isLoadingThumbnail else {
            return
        }
        isLoadingThumbnail = true
        thumbnailTask = Task { [weak self] in
            // MARK: - Splat3D Integration: Thumbnail
            // getSceneThumbnail sends the API key, which a private scene needs.
            let data = try? await client.getSceneThumbnail(id: sceneID)
            guard let self else {
                return
            }
            self.isLoadingThumbnail = false
            // Only for the run's current scene.
            guard self.sceneID == sceneID, let data, let image = UIImage(data: data) else {
                return
            }
            self.thumbnail = image
        }
    }

    // MARK: - Delete

    /// Delete the complete scene.
    /// - Returns: whether it was deleted; if not, deleteError says why.
    func deleteCompletedScene() async -> Bool {
        guard case .complete(let scene) = state, let client else {
            return false
        }
        isDeleting = true
        deleteError = nil
        defer { isDeleting = false }

        do {
            // MARK: - Splat3D Integration: Delete
            try await client.deleteScene(id: scene.id)
        } catch {
            if case SplatError.unauthorized = error {
                onKeyRejected?()
            }
            deleteError = error.localizedDescription
            return false
        }
        return true
    }

    // MARK: - Helpers

    /// Where an interrupted run picks up: resume launches first after an
    /// upload or launch stopped.
    private static func step(resuming phase: SplatError.Interruption.Phase) -> RunProgress.Step {
        phase == .wait ? .processing : .launching
    }

    private static func captureUnreadable(sceneID: String?) -> FailedRun {
        FailedRun(
            title: "The saved capture can't be read",
            detail: "Without it Splat3D Capture can't rebuild the launch exactly. A scene that was launched keeps processing, and shows in Scenes.",
            charges: nil,
            sceneID: sceneID,
            retry: .impossible
        )
    }
}

/// Equal only to itself, for navigation: no two captures are the same.
extension CaptureRun: Hashable {

    nonisolated static func == (lhs: CaptureRun, rhs: CaptureRun) -> Bool {
        lhs === rhs
    }

    nonisolated func hash(into hasher: inout Hasher) {
        hasher.combine(ObjectIdentifier(self))
    }
}

// MARK: - Splat3D Integration: Reading errors
//
// What an error from createAndProcess or resume means for the run. The SDK
// throws .interrupted only when resume can make progress, and the error
// itself when nothing can: a failed, cancelled or deleted scene, or a request
// the API refuses outright.

enum RunOutcome {
    case paused(PausedRun)
    case failed(FailedRun)

    /// Who cancelled a run that ended in CancellationError.
    enum Canceller {
        /// The app, e.g. a discarded run.
        case app
        /// iOS ended the app's background time.
        case backgroundTimeExpiry
    }

    /// The API's error codes (api/src/lib/scenes.ts in the Splat3D repo).
    private enum Code {
        static let insufficientCredits = "insufficient_credits"
        static let queueFull = "queue_full"
        static let quotaExceeded = "quota_exceeded"
        static let sourceMissing = "source_missing"
        static let sourceUnusable = "source_unusable"
        static let conflict = "conflict"
    }

    /// processScene's message when the video never landed, from servers that
    /// send it without the code.
    private static let sourceMissingMessage = "Source file not found"

    /// RFC 9110 §15.5.4: storage refusing an expired upload URL.
    private static let forbidden = 403
    private static let clientErrors = 400..<500

    /// Why an upload failed before sending: the file is missing or empty.
    private static let unsendableFile: Set<URLError.Code> = [.fileDoesNotExist, .noPermissionsToReadFile, .fileIsDirectory, .zeroByteResource]

    init(_ error: Error, sceneID: String?, cancelledBy canceller: Canceller) {
        if case SplatError.interrupted(let interruption) = error {
            self = Self.interrupted(interruption, cancelledBy: canceller)
            return
        }
        if let failed = Self.final(error, sceneID: sceneID) {
            self = .failed(failed)
            return
        }
        // No scene yet: creating it failed, or was cancelled. Resume starts over.
        let cause = Self.cause(of: error, cancelledBy: canceller)
        self = .paused(PausedRun(sceneID: nil, phase: nil, cause: cause, interruption: nil))
    }

    private static func interrupted(_ interruption: SplatError.Interruption, cancelledBy canceller: Canceller) -> RunOutcome {
        // Refusals a repeat of the same launch would meet again.
        if let refusal = (interruption.underlying as? SplatError)?.apiError {
            switch refusal.code {
            case Code.sourceUnusable:
                return .failed(FailedRun(
                    title: "The server can't use this capture",
                    detail: refusal.message,
                    charges: "Nothing was charged.",
                    sceneID: interruption.sceneID,
                    retry: .impossible,
                    leftoverScene: .delete
                ))
            case Code.conflict:
                return .failed(FailedRun(
                    title: "Launched with other settings",
                    detail: refusal.message,
                    charges: "The scene was charged at most once. Scenes shows how it went.",
                    sceneID: interruption.sceneID,
                    retry: .impossible
                ))
            default:
                break
            }
        }
        let cause = cause(of: interruption.underlying, cancelledBy: canceller)
        return .paused(PausedRun(sceneID: interruption.sceneID, phase: interruption.phase, cause: cause, interruption: interruption))
    }

    /// Errors that end the run, with what could come next.
    private static func final(_ error: Error, sceneID: String?) -> FailedRun? {
        switch error {
        case SplatError.processingFailed(let reason):
            return FailedRun(
                title: "Processing failed",
                detail: reason.isEmpty ? "The pipeline couldn't build this scene." : reason,
                charges: FailedRun.refunded,
                sceneID: sceneID,
                retry: .processAgain
            )
        case SplatError.cancelled:
            return FailedRun(
                title: "Scene cancelled",
                detail: "It was cancelled on the server, for example from the dashboard.",
                charges: "A job that had already started isn't refunded.",
                sceneID: sceneID,
                retry: .processAgain
            )
        case SplatError.notFound:
            return FailedRun(title: "Scene deleted", detail: "The scene no longer exists.", charges: nil, sceneID: sceneID, retry: .processAgain)
        case SplatError.notStarted:
            return FailedRun(
                title: "Processing never started",
                detail: "The video didn't reach the server, so no job was launched.",
                charges: "Nothing was charged.",
                sceneID: sceneID,
                retry: .uploadAgain
            )
        case SplatError.uploadFailed(let cause as URLError) where cause.code == .dataLengthExceedsMaximum:
            return FailedRun(
                title: "This file is too large",
                detail: "The app can send up to 5 GB. Trim the clip, or upload it on splat-3d.com, which takes up to 10 GB.",
                charges: "Nothing was charged.",
                sceneID: sceneID,
                retry: .impossible
            )
        case SplatError.uploadFailed(let cause as URLError) where unsendableFile.contains(cause.code):
            return FailedRun(
                title: "The capture file is gone",
                detail: "The saved video is missing or empty, so it can't be sent. Scan again.",
                charges: "Nothing was charged.",
                sceneID: sceneID,
                retry: .impossible
            )
        case let error as SplatError where isSourceMissing(error):
            return FailedRun(
                title: "The upload didn't finish",
                detail: "The app closed before the video finished uploading, and this scene can't take it now.",
                charges: "Nothing was charged.",
                sceneID: sceneID,
                retry: .uploadAgain
            )
        case SplatError.requestFailed(let refusal) where refusal.statusCode == forbidden && refusal.code == nil:
            return FailedRun(
                title: "The upload link expired",
                detail: "Storage refused the upload. Its link lasts about an hour.",
                charges: "Nothing was charged.",
                sceneID: sceneID,
                retry: .uploadAgain
            )
        case SplatError.requestFailed(let refusal) where clientErrors.contains(refusal.statusCode):
            return FailedRun(
                title: "The API refused the request",
                detail: refusal.message,
                charges: "Nothing was charged.",
                sceneID: sceneID,
                retry: .impossible
            )
        default:
            return nil
        }
    }

    private static func cause(of error: Error, cancelledBy canceller: Canceller) -> PausedRun.Cause {
        if error is CancellationError {
            return canceller == .backgroundTimeExpiry ? .backgrounded : .other("The run was stopped.")
        }
        if case SplatError.timeout = error {
            return .timedOut
        }
        if case SplatError.unauthorized = error {
            return .keyRejected
        }
        if let refusal = (error as? SplatError)?.apiError {
            switch refusal.code {
            case Code.insufficientCredits:
                return .insufficientCredits
            case Code.queueFull:
                return .queueFull
            case Code.quotaExceeded:
                return .quotaExceeded
            default:
                return .other(refusal.message)
            }
        }
        if isConnection(error) {
            return .connection
        }
        return .other(error.localizedDescription)
    }

    /// A network failure, from the API or the upload.
    private static func isConnection(_ error: Error) -> Bool {
        if error is URLError {
            return true
        }
        if case SplatError.uploadFailed(let cause) = error {
            return cause is URLError
        }
        return false
    }

    private static func isSourceMissing(_ error: SplatError) -> Bool {
        guard let refusal = error.apiError else {
            return false
        }
        return refusal.code == Code.sourceMissing || refusal.message.hasPrefix(sourceMissingMessage)
    }
}

// MARK: - What a pause means

extension PausedRun {

    var title: String {
        switch cause {
        case .connection:
            return "Connection lost"
        case .backgrounded:
            return "Paused in the background"
        case .appClosed:
            return "A capture is waiting"
        case .insufficientCredits:
            return "Not enough credits"
        case .queueFull:
            return "Too many scenes processing"
        case .quotaExceeded:
            return "Monthly limit reached"
        case .keyRejected:
            return "Signed out"
        case .timedOut:
            return "Still processing"
        case .other:
            return "Stopped"
        }
    }

    /// What the pause says. Built from the error code, never from the API's
    /// message, which sends people to "Upgrade your plan".
    func detail(_ links: PurchaseLinks) -> String {
        switch cause {
        case .connection:
            return "The network dropped before Splat3D Capture heard back."
        case .backgrounded:
            return "iOS paused Splat3D Capture soon after you left it. It picks up when you come back, or tap Resume."
        case .appClosed:
            return "Splat3D Capture closed while this capture was on its way. Resume picks up where it stopped."
        case .insufficientCredits:
            return links == .shown
                ? "Not enough credits. Add credits, then Resume."
                : "Not enough credits. Resume once your account has enough credits."
        case .queueFull:
            return "Your plan allows only so many scenes processing at once. Resume when one finishes."
        case .quotaExceeded:
            return links == .shown
                ? "Monthly limit reached. Change your plan in billing, or Resume next month."
                : "Monthly limit reached. Resume next month."
        case .keyRejected:
            return AppAuth.signedOutNotice
        case .timedOut:
            return "Splat3D Capture stopped waiting, but the job may still finish. Resume keeps watching."
        case .other(let message):
            return message
        }
    }

    /// What has been charged, and what Resume will charge.
    var charges: String {
        guard sceneID != nil else {
            return "The scene wasn't created. Nothing was charged."
        }
        if refusedBeforeCharging {
            return "Nothing was charged."
        }
        if phase == .upload {
            return "Nothing has been charged yet."
        }
        if phase == .launch {
            return "If the launch reached the server, Resume replays it: you're charged once."
        }
        if phase == .wait {
            return "Processing was charged once, and keeps running on the server."
        }
        return "A launch that went through is replayed, not charged again."
    }

    /// The API refuses these launches before charging anything.
    private var refusedBeforeCharging: Bool {
        switch cause {
        case .insufficientCredits, .queueFull, .quotaExceeded:
            return true
        default:
            return false
        }
    }
}

// MARK: - Connectivity

/// Whether the device has a network path, for the progress screen.
@MainActor
final class Connectivity: ObservableObject {

    @Published private(set) var isOnline = true

    private let monitor = NWPathMonitor()

    init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let online = path.status == .satisfied
            Task { @MainActor in
                self?.isOnline = online
            }
        }
        monitor.start(queue: DispatchQueue(label: "SplatCapture.connectivity"))
    }

    #if DEBUG
    /// A fixed answer, without watching the network, for PreviewHarness.
    init(previewOnline isOnline: Bool) {
        self.isOnline = isOnline
    }
    #endif

    deinit {
        monitor.cancel()
    }
}

// MARK: - Presets

extension ScenePreset {
    /// The SDK's parameters for this preset. Ultra also builds LOD.
    var params: SceneParams {
        switch self {
        case .fast:
            return .fast
        case .standard:
            return .standard
        case .quality:
            return .quality
        case .ultra:
            return .ultra
        }
    }

    /// Resolution, training length and typical time, from the SDK's
    /// ScenePreset documentation.
    var summary: String {
        switch self {
        case .fast:
            return "800 px · 3K iterations · about 3 min"
        case .standard:
            return "1600 px · 7K iterations · about 13 min"
        case .quality:
            return "1600 px · 15K iterations · about 25 min"
        case .ultra:
            return "Full resolution · 30K iterations · about 45 min"
        }
    }
}

// MARK: - Previews

#if DEBUG
extension CaptureModel {
    /// The device and capture a preview pretends to have.
    struct PreviewSetup {
        var hasLiDAR = true
        var cameraAccess = AVAuthorizationStatus.authorized
        var scanning: (poses: Int, frames: Int, elapsed: TimeInterval, tracking: TrackingStatus?)?
    }

    /// A model in a fixed state, for PreviewHarness. Its runs have no
    /// client, so nothing it shows can reach the API.
    static func preview(_ setup: PreviewSetup = PreviewSetup(), runs: [CaptureRun] = []) -> CaptureModel {
        let model = CaptureModel(
            hasLiDAR: setup.hasLiDAR,
            cameraAccess: setup.cameraAccess,
            library: CaptureLibrary(directory: FileManager.default.temporaryDirectory.appendingPathComponent("PreviewCaptures")),
            runs: runs,
            credentials: nil,
            onKeyRejected: {},
            onAccountChanged: {}
        )
        model.isPreview = true
        if let scanning = setup.scanning {
            model.scanState = .scanning
            model.poseCount = scanning.poses
            model.frameCount = scanning.frames
            model.elapsed = scanning.elapsed
            model.tracking = scanning.tracking
        }
        return model
    }
}

extension CaptureRun {
    /// A run in a fixed state, for PreviewHarness, with no client.
    static func preview(
        _ state: RunState,
        title: String = "Capture Dec 5 at 3:41 PM",
        preset: ScenePreset = .fast,
        thumbnail: UIImage? = nil
    ) -> CaptureRun {
        let store = CaptureLibrary(directory: FileManager.default.temporaryDirectory.appendingPathComponent("PreviewCaptures")).newStore()
        let run = CaptureStore.Run(sceneID: nil, preset: preset, title: title, createdAt: Date())
        let preview = CaptureRun(client: nil, session: nil, transfers: TransferWatcher(), store: store, run: run, state: state)
        preview.thumbnail = thumbnail
        return preview
    }
}
#endif
