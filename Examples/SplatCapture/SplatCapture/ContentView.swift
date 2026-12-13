import SwiftUI
import ARKit
import SceneKit
import Splat3D
#if DEBUG
import CapturePace
#endif

// MARK: - Splat3D Integration: Configuration
//
// 1. The app holds no API key. The user signs in on splat-3d.com and the app
//    gets a key made for this device, kept in the Keychain (AccountSession.swift).
//    Each screen's model builds its own SplatClient from those credentials.
// 2. The SDK entry points used in this app:
//    - SplatScanner  — captures video + ARKit poses (CaptureModel.swift)
//    - SplatClient   — uploads and processes via the Splat API, resumes an
//                      interrupted run without paying twice, fetches the
//                      thumbnail and deletes (CaptureModel.swift); lists and
//                      deletes scenes (RecentScenesView.swift) and downloads
//                      their SPZ (SceneViewer.swift); reads the month's usage
//                      (AccountSession.swift)
//    - ARKitPose     — pose format sent to the API (handled internally by
//                      SplatScanner, and saved by CaptureStore.swift)
// 3. SplatKit (github.com/Xget7/splatkit-ios, MIT) draws the downloaded scene
//    natively: see SplatWorldView.swift.

// MARK: - Mesh Material

/// Opacity of the scanned surface overlay.
private let meshOpacity: CGFloat = 0.4

/// Shared material for the scanned surface overlay, in the dark theme's
/// accent: the camera view is always dark.
private let meshMaterial: SCNMaterial = {
    let mat = SCNMaterial()
    mat.diffuse.contents = Palette.UI.accent
        .resolvedColor(with: UITraitCollection(userInterfaceStyle: .dark))
        .withAlphaComponent(meshOpacity)
    mat.isDoubleSided = true
    mat.fillMode = .fill
    mat.lightingModel = .constant
    mat.writesToDepthBuffer = true
    mat.readsFromDepthBuffer = true
    mat.blendMode = .alpha
    return mat
}()

private let meshWireframeMaterial: SCNMaterial = {
    let mat = SCNMaterial()
    mat.diffuse.contents = UIColor(red: 1.0, green: 1.0, blue: 1.0, alpha: 0.95)
    mat.isDoubleSided = true
    mat.fillMode = .lines
    mat.lightingModel = .constant
    mat.writesToDepthBuffer = false
    return mat
}()

// MARK: - ARMeshAnchor -> SCNGeometry

extension ARMeshGeometry {
    /// Convert ARKit mesh geometry to a SceneKit geometry for rendering.
    func toSCNGeometry() -> SCNGeometry {
        // Vertices
        let vertexSource = SCNGeometrySource(
            buffer: vertices.buffer,
            vertexFormat: vertices.format,
            semantic: .vertex,
            vertexCount: vertices.count,
            dataOffset: vertices.offset,
            dataStride: vertices.stride
        )

        // Triangle indices — ARKit uses uint32 per index, 3 per face
        let indexData = Data(
            bytesNoCopy: faces.buffer.contents(),
            count: faces.buffer.length,
            deallocator: .none
        )

        // Two elements sharing the same triangles: fill + wireframe edges
        let fillElement = SCNGeometryElement(
            data: indexData,
            primitiveType: .triangles,
            primitiveCount: faces.count,
            bytesPerIndex: MemoryLayout<UInt32>.size
        )

        let wireElement = SCNGeometryElement(
            data: indexData,
            primitiveType: .triangles,
            primitiveCount: faces.count,
            bytesPerIndex: MemoryLayout<UInt32>.size
        )

        let geometry = SCNGeometry(
            sources: [vertexSource],
            elements: [fillElement, wireElement]
        )
        // First material = filled surface, second = wireframe edges
        geometry.materials = [meshMaterial, meshWireframeMaterial]
        return geometry
    }
}

// MARK: - ARCameraView

/// Wraps an ARSCNView with live mesh overlay showing scanned surfaces.
struct ARCameraView: UIViewRepresentable {

    let session: ARSession

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView()
        view.session = session
        view.automaticallyUpdatesLighting = true
        view.rendersContinuously = true
        view.delegate = context.coordinator
        return view
    }

    func updateUIView(_ uiView: ARSCNView, context: Context) {
        if uiView.session !== session {
            uiView.session = session
        }
    }

    final class Coordinator: NSObject, ARSCNViewDelegate {

        private let meshHaptic = UIImpactFeedbackGenerator(style: .medium)
        private var meshAnchorCount = 0

        func renderer(_ renderer: any SCNSceneRenderer, nodeFor anchor: ARAnchor) -> SCNNode? {
            guard let meshAnchor = anchor as? ARMeshAnchor else { return nil }

            // Haptic pulse when a new mesh chunk is discovered
            meshAnchorCount += 1
            if meshAnchorCount % 2 == 0 {
                meshHaptic.impactOccurred(intensity: 0.7)
            }

            let node = SCNNode(geometry: meshAnchor.geometry.toSCNGeometry())
            return node
        }

        func renderer(_ renderer: any SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) {
            guard let meshAnchor = anchor as? ARMeshAnchor else { return }
            node.geometry = meshAnchor.geometry.toSCNGeometry()
        }
    }
}

// MARK: - Navigation

/// Screens pushed on the main navigation stack.
enum Route: Hashable {
    case recentScenes
    /// A complete scene, for the viewer and its info sheet.
    case viewer(SplatScene)
    /// One capture on this phone, at whatever state it is in.
    case run(CaptureRun)

    // SplatScene is Equatable but not Hashable. Equal scenes share an ID,
    // so hashing the ID keeps equal routes' hashes equal.
    func hash(into hasher: inout Hasher) {
        switch self {
        case .recentScenes:
            // No payload: every such route is equal.
            break
        case .viewer(let scene):
            hasher.combine(scene.id)
        case .run(let run):
            hasher.combine(run)
        }
    }
}

// MARK: - ContentView

struct ContentView: View {

    let credentials: AccountSession.APICredentials
    let session: AccountSession

    @StateObject private var model: CaptureModel
    @StateObject private var scenes: RecentScenesModel
    @StateObject private var connectivity = Connectivity()

    init(credentials: AccountSession.APICredentials, session: AccountSession) {
        self.credentials = credentials
        self.session = session
        let keyRejected: @MainActor () -> Void = { [weak session] in session?.keyRejected(credentials) }
        // One list for Home's scenes and Scenes, so both show the same.
        let scenes = RecentScenesModel(credentials: credentials, onKeyRejected: keyRejected)
        _scenes = StateObject(wrappedValue: scenes)
        _model = StateObject(wrappedValue: CaptureModel(
            credentials: credentials,
            onKeyRejected: keyRejected,
            // A launch was charged, or a scene stopped processing: the
            // credits and the scenes have changed.
            onAccountChanged: { [weak session, weak scenes] in
                Task {
                    await session?.refresh()
                    await scenes?.load()
                }
            }
        ))
    }

    var body: some View {
        CaptureRoot(model: model, scenes: scenes, connectivity: connectivity, session: session, credentials: credentials)
    }
}

/// The app's screens for one capture model: scanning full screen, and Home
/// on a navigation stack with each capture, Scenes and the viewer.
struct CaptureRoot: View {

    @ObservedObject var model: CaptureModel
    @ObservedObject var scenes: RecentScenesModel
    @ObservedObject var connectivity: Connectivity
    let session: AccountSession
    /// `nil` in previews, which reach no API.
    let credentials: AccountSession.APICredentials?

    @State private var showsAccount = false
    @State private var path = NavigationPath()

    // Fast by default: the quickest and cheapest preset, for trying things out.
    @AppStorage("scenePreset") private var preset = ScenePreset.fast
    @Environment(\.scenePhase) private var scenePhase

    private var gate: CaptureGate {
        CaptureGate(model: model, rules: CaptureRules(account: session.account, usage: session.usage, preset: preset))
    }

    var body: some View {
        Group {
            if model.scanState == .scanning {
                ScanningView(model: model, preset: preset)
            } else {
                NavigationStack(path: $path) {
                    HomeView(model: model, scenes: scenes, session: session, preset: $preset, gate: gate, onStart: startCapture)
                        .toolbar {
                            // "⚡ 80 credits" and the account, apart.
                            ToolbarItem(placement: .topBarTrailing) {
                                Button {
                                    showsAccount = true
                                } label: {
                                    // Not a Label: the bar would show its
                                    // icon alone.
                                    HStack(spacing: 6) {
                                        Image(systemName: "bolt")
                                            .foregroundStyle(Palette.accent)
                                        Text(creditsText)
                                            .fontWeight(.semibold)
                                            .monospacedDigit()
                                    }
                                }
                                .accessibilityLabel(creditsLabel)
                                .accessibilityIdentifier("home.credits")
                            }
                            if #available(iOS 26.0, *) {
                                ToolbarSpacer(.fixed, placement: .topBarTrailing)
                            }
                            ToolbarItem(placement: .topBarTrailing) {
                                Button {
                                    showsAccount = true
                                } label: {
                                    Label("Account", systemImage: "person.crop.circle")
                                }
                                .accessibilityIdentifier("home.account")
                            }
                        }
                        .navigationDestination(for: Route.self) { route in
                            switch route {
                            case .recentScenes:
                                RecentScenesView(model: scenes)
                            case .viewer(let scene):
                                SceneViewerScreen(
                                    scene: scene,
                                    credentials: credentials,
                                    onKeyRejected: keyRejected,
                                    onSceneChanged: { scenes.replace($0) }
                                )
                            case .run(let run):
                                RunScreen(
                                    model: model,
                                    run: run,
                                    connectivity: connectivity,
                                    showsPurchaseLinks: session.showsPurchaseLinks,
                                    onScanAgain: scanAgain
                                )
                            }
                        }
                        .sheet(isPresented: $showsAccount) {
                            AccountView(session: session, runIsActive: model.hasActiveRun)
                        }
                }
            }
        }
        // initial: a launch that finds a run the app was killed in resumes it.
        .onChange(of: scenePhase, initial: true) { _, phase in
            if phase == .active {
                model.appBecameActive()
                Task { await session.refresh() }
            }
        }
        .onChange(of: connectivity.isOnline) { _, online in
            if online {
                model.networkReturned()
            }
        }
        // An .insv shared to the app (Open in, AirDrop) arrives here.
        .onOpenURL { url in
            Task { await model.importFiles([url], preset: preset) }
        }
    }

    /// "120 credits", or "Credits" until the account has loaded.
    private var creditsText: String {
        guard let account = session.account else {
            return "Credits"
        }
        return "\(account.creditBalance.formatted()) credits"
    }

    private var creditsLabel: String {
        session.account == nil ? "Account" : "\(creditsText). Account"
    }

    private func startCapture() {
        Task { await model.startScan() }
    }

    /// Scan something else, from a capture's screen: back to Home, and
    /// straight into the camera when nothing stops a capture there.
    private func scanAgain() {
        path = NavigationPath()
        if gate.canCapture {
            startCapture()
        }
    }

    private func keyRejected() {
        guard let credentials else {
            return
        }
        session.keyRejected(credentials)
    }
}

// MARK: - What stops a capture

/// Whether Start capture is on, and if not, why: the device, the camera,
/// then the account. A note under the buttons says it.
struct CaptureGate {

    /// Why Start capture is off, worst first, or a warning with it on.
    enum Note: Equatable {
        case noLiDAR
        case cameraOff
        case credits(ScenePreset)
        case monthlyLimit(Int)
        /// Start stays on: the scan's launch waits for a free slot.
        case processing(String)
    }

    let canCapture: Bool
    /// Importing needs no LiDAR or camera, only the account.
    let canImport: Bool
    let note: Note?

    @MainActor
    init(model: CaptureModel, rules: CaptureRules) {
        let cameraOff = model.cameraAccess == .denied || model.cameraAccess == .restricted
        canImport = !rules.blocksStart
        // Off while the last scan's video is being finished.
        canCapture = model.hasLiDAR && !cameraOff && canImport && model.scanState == .idle

        if !model.hasLiDAR {
            note = .noLiDAR
        } else if cameraOff {
            note = .cameraOff
        } else if case .credits(let preset, _, _) = rules.block {
            note = .credits(preset)
        } else if case .monthlyLimit(let limit) = rules.block {
            note = .monthlyLimit(limit)
        } else if let warning = rules.warning {
            note = .processing(warning)
        } else {
            note = nil
        }
    }
}

/// Copy shared by Home and Welcome.
enum HomeCopy {
    static let noLiDAR = "Capturing needs an iPhone with LiDAR. You can still import 360° files and view your scenes."
}

// MARK: - Home

/// The start screen: captures in progress, the latest scenes, Import 360°,
/// and at the foot the preset and Start capture, which a capture uploading
/// or processing doesn't stop. Anything that stops a capture says why under
/// the buttons, and the scenes stay open.
struct HomeView: View {

    @ObservedObject var model: CaptureModel
    @ObservedObject var scenes: RecentScenesModel
    let session: AccountSession
    @Binding var preset: ScenePreset
    let gate: CaptureGate
    let onStart: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var isImporting = false

    /// The scenes Home shows; See all has the rest.
    private static let sceneCount = 4
    private static let sectionSpacing: CGFloat = 28

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Self.sectionSpacing) {
                if let notice = model.notice {
                    noticeCard(notice)
                }
                if !model.runs.isEmpty {
                    inProgress
                }
                scenesSection
                importCard
            }
            .padding(.horizontal, Theme.margin)
            .padding(.top, 8)
            .padding(.bottom, Self.sectionSpacing)
        }
        .background(Palette.ground)
        .navigationTitle("Capture")
        .navigationBarTitleDisplayMode(.large)
        .task { await scenes.load() }
        .refreshable {
            await scenes.load()
            await session.refresh()
        }
        .actionBar { dock }
        .fileImporter(
            isPresented: $isImporting,
            allowedContentTypes: Import360.pickableTypes,
            allowsMultipleSelection: true
        ) { result in
            picked(result)
        }
    }

    // MARK: Sections

    private func noticeCard(_ notice: HomeNotice) -> some View {
        Card {
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Image(systemName: notice.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                    .foregroundStyle(notice.isError ? Palette.alarm : Palette.done)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(notice.title)
                        .font(.headline)
                    Text(notice.detail)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    Button("Dismiss") {
                        model.notice = nil
                    }
                    .actionStyle(.secondary, width: .fitted)
                    .padding(.top, 6)
                    .accessibilityIdentifier("home.notice.dismiss")
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(16)
        }
        .accessibilityElement(children: .contain)
    }

    private var inProgress: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle(text: "In progress")
            Card {
                ForEach(Array(model.runs.enumerated()), id: \.element.id) { index, run in
                    if index > 0 {
                        Divider()
                            .padding(.leading, RunRow.textInset)
                    }
                    NavigationLink(value: Route.run(run)) {
                        RunRow(run: run)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("home.run.\(index)")
                }
            }
        }
    }

    private var scenesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                SectionTitle(text: "Scenes")
                Spacer()
                NavigationLink("See all", value: Route.recentScenes)
                    .accessibilityIdentifier("home.seeAll")
            }
            SceneGrid(model: scenes, limit: Self.sceneCount)
        }
    }

    private var importCard: some View {
        Button {
            isImporting = true
        } label: {
            Card {
                HStack(spacing: 14) {
                    Image(systemName: "pano")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(Palette.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Import 360° files")
                            .font(.headline)
                        Text("Insta360 video, or \(Import360.minimumPhotos)+ photos")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .padding(16)
            }
        }
        .buttonStyle(.plain)
        .disabled(!gate.canImport)
        .opacity(gate.canImport ? 1 : 0.5)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint("Pick an Insta360 video or photos in Files")
        .accessibilityIdentifier("home.import360")
    }

    // MARK: Dock

    /// The preset and Start capture side by side; stacked when the text is
    /// too large. Then why Start is off, if it is.
    @ViewBuilder
    private var dock: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 10))
            : AnyLayout(HStackLayout(spacing: 10))
        layout {
            presetMenu
            Button(action: onStart) {
                Label("Start capture", systemImage: "camera")
            }
            .actionStyle(.primary)
            .disabled(!gate.canCapture)
            .accessibilityIdentifier("home.startCapture")
        }
        if let note = gate.note {
            dockNote(note)
        }
    }

    /// "Standard 20 ⌄": the preset and its cost, a menu of the four.
    private var presetMenu: some View {
        Menu {
            Picker("Preset", selection: $preset) {
                ForEach(ScenePreset.allCases, id: \.self) { option in
                    Text(menuTitle(option))
                        .tag(option)
                }
            }
        } label: {
            HStack(spacing: 6) {
                Text(preset.title)
                    .fontWeight(.semibold)
                    .foregroundStyle(.primary)
                if let cost = cost(of: preset) {
                    Text(cost.formatted())
                        .foregroundStyle(.secondary)
                }
                Image(systemName: "chevron.down")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 18)
            .frame(minHeight: 50)
            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil)
            .background(Palette.placeholder, in: Capsule())
            .contentShape(Capsule())
        }
        .accessibilityLabel("Preset")
        .accessibilityValue(menuTitle(preset))
        .accessibilityIdentifier("home.preset")
    }

    @ViewBuilder
    private func dockNote(_ note: CaptureGate.Note) -> some View {
        switch note {
        case .noLiDAR:
            ActionNote(HomeCopy.noLiDAR)
        case .cameraOff:
            ActionNote("Camera access is off. Turn on Camera for Splat3D Capture in Settings.")
            Button("Open Settings") {
                guard let settings = URL(string: UIApplication.openSettingsURLString) else {
                    return
                }
                UIApplication.shared.open(settings)
            }
            .font(.footnote.weight(.semibold))
            .accessibilityIdentifier("home.openSettings")
        case .credits(let preset):
            ActionNote("Not enough credits for \(preset.title).")
            if session.showsPurchaseLinks {
                Link("Add credits", destination: AppEnvironment.billingURL)
                    .font(.footnote.weight(.semibold))
                    .accessibilityIdentifier("home.addCredits")
            }
        case .monthlyLimit(let limit):
            ActionNote("Monthly limit reached. You've used all \(limit) scenes this month.")
        case .processing(let warning):
            ActionNote(warning)
        }
    }

    // MARK: Helpers

    private func cost(of option: ScenePreset) -> Int? {
        session.account?.presets.first { $0.preset == option }?.credits
    }

    /// "Standard · 20 credits", once the account has loaded.
    private func menuTitle(_ option: ScenePreset) -> String {
        guard let cost = cost(of: option) else {
            return option.title
        }
        return "\(option.title) · \(cost) credits"
    }

    /// Hand picked files to the model, which says what it can't upload.
    private func picked(_ result: Result<[URL], Error>) {
        switch result {
        case .success(let urls):
            Task { await model.importFiles(urls, preset: preset) }
        case .failure(let error):
            model.notice = HomeNotice(title: "Couldn't open the files", detail: error.localizedDescription)
        }
    }
}

/// A section's title on Home: "In progress", "Scenes".
struct SectionTitle: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.title2.bold())
            .accessibilityAddTraits(.isHeader)
    }
}

/// A grouped card, as in Settings: the card color, the system's corners.
struct Card<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Palette.card, in: RoundedRectangle(cornerRadius: Theme.cardCorner, style: .continuous))
    }
}

// MARK: - Scanning

/// The camera with the scanned mesh, and the capture's time, tracking and
/// the shutter floating over it on glass. The shutter's ring fills to the
/// 30 s minimum.
///
///   [×]        ● 0:18        ● Moving fast
///     turn 9 px · move 4 px · 0.42 rad/s · 0.12 m/s    Debug builds only
///
///        ┌ Slow down ──────────────┐   only while moving fast
///        └─────────────────────────┘
///
///          12 s to the 30 s minimum
///                 (■)          Standard
struct ScanningView: View {

    @ObservedObject var model: CaptureModel
    let preset: ScenePreset

    /// Set by Stop and upload or Cancel, so the other can't run after it.
    @State private var isStopping = false
    @State private var confirmingCancel = false
    /// Set by Stop before CaptureLength.minimum: keep recording or discard.
    @State private var confirmingShortStop = false
    /// The scan's length when that Stop was tapped; recording goes on under the dialog.
    @State private var shortStopAt: TimeInterval = 0

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if DEBUG
    @Environment(\.previewBackdrop) private var previewBackdrop
    #endif

    /// Space between glass surfaces; closer ones blend on iOS 26.
    private static let glassSpacing: CGFloat = 12
    private static let recordingDot: CGFloat = 10
    /// Most space between the Slow down card and the minimum.
    private static let slowDownLift: CGFloat = 96
    @ScaledMetric(relativeTo: .title) private var closeSize: CGFloat = 52

    var body: some View {
        ZStack {
            if let session = model.arSession {
                ARCameraView(session: session)
                    .ignoresSafeArea()
            } else {
                cameraStandIn
            }

            VStack(spacing: Self.glassSpacing) {
                GlassGroup(spacing: Self.glassSpacing) {
                    topBar
                }
                #if DEBUG
                paceReadout
                #endif

                Spacer()

                // Low, near the stop button, where the eye already is.
                if model.tracking?.isTooFast == true {
                    SlowDownCard()
                        .transition(.opacity.combined(with: .scale(scale: 0.95)))
                    Spacer(minLength: 0)
                        .frame(maxHeight: Self.slowDownLift)
                }

                GlassGroup(spacing: Self.glassSpacing) {
                    VStack(spacing: 16) {
                        if let left = secondsToMinimum {
                            // Whole at any text size: it wraps, and takes
                            // its height before the space above does.
                            Text("\(left) s to the \(Int(CaptureLength.minimum)) s minimum")
                                .font(.subheadline.weight(.medium))
                                .monospacedDigit()
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, 16)
                                .padding(.vertical, 8)
                                .glassSurface(in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                                .accessibilityLabel("\(left) seconds to the \(Int(CaptureLength.minimum)) second minimum")
                                .accessibilityIdentifier("scan.minimum")
                        }
                        shutterRow
                    }
                }
            }
            .padding(Theme.margin)
            .animation(.easeInOut(duration: 0.25), value: model.tracking?.isTooFast)
            // Stop came before the API's minimum. Keep recording leaves the
            // scan running; Discard throws it away as Cancel does.
            .confirmationDialog("Keep recording?", isPresented: $confirmingShortStop, titleVisibility: .visible) {
                Button("Keep recording", role: .cancel) {}
                Button("Discard scan", role: .destructive) {
                    isStopping = true
                    Task { await model.cancelScan() }
                }
            } message: {
                Text("Still recording. You tapped Stop at \(clock(shortStopAt)). Splat3D needs at least \(CaptureLength.minimumText) of video to build a scene. Discarding deletes the video and poses: nothing is uploaded or charged.")
            }
        }
        .environment(\.colorScheme, .dark)
        .confirmationDialog("Discard this scan?", isPresented: $confirmingCancel, titleVisibility: .visible) {
            Button("Discard scan", role: .destructive) {
                isStopping = true
                Task { await model.cancelScan() }
            }
        } message: {
            Text("The video and poses are deleted. Nothing is uploaded or charged.")
        }
        .onChange(of: model.tracking?.isTooFast) { _, tooFast in
            // VoiceOver users can't see the card come up.
            if tooFast == true {
                AccessibilityNotification.Announcement("Slow down").post()
            }
        }
    }

    /// Cancel, the time and the tracking in a row; at accessibility sizes
    /// the tracking goes under them.
    @ViewBuilder
    private var topBar: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: Self.glassSpacing) {
                HStack {
                    closeButton
                    Spacer()
                    timer
                }
                trackingLabel
            }
        } else {
            ZStack {
                HStack(alignment: .center) {
                    closeButton
                    Spacer()
                    trackingLabel
                }
                timer
            }
        }
    }

    private var closeButton: some View {
        Button {
            confirmingCancel = true
        } label: {
            Image(systemName: "xmark")
                .font(.title3.weight(.semibold))
                .frame(width: closeSize, height: closeSize)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .glassSurface(in: Circle(), interaction: .interactive)
        .disabled(isStopping)
        .accessibilityLabel("Cancel")
        .accessibilityHint("Discards this scan")
        .accessibilityIdentifier("scan.cancel")
    }

    /// "● 0:18", the recording dot in red.
    private var timer: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(Palette.alarm)
                .frame(width: Self.recordingDot, height: Self.recordingDot)
                .accessibilityHidden(true)
            Text(clock(model.elapsed))
                .font(.title3.weight(.semibold))
                .monospacedDigit()
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .glassSurface(in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Recording, \(clock(model.elapsed))")
        .accessibilityIdentifier("scan.timer")
    }

    /// ARKit's tracking: "● Tracking well", "● Moving fast".
    @ViewBuilder
    private var trackingLabel: some View {
        if let tracking = model.tracking {
            HStack(spacing: 8) {
                Circle()
                    .fill(tracking.color)
                    .frame(width: Self.recordingDot, height: Self.recordingDot)
                    .accessibilityHidden(true)
                Text(tracking.text)
                    .font(.subheadline.weight(.medium))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .glassSurface(in: Capsule())
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("scan.tracking")
        }
    }

    #if DEBUG
    /// The pace check's blurs, then its turn rate and speed, so Zach can
    /// tell us what slow and fast swings measure while its limit is tuned.
    @ViewBuilder
    private var paceReadout: some View {
        if let reading = model.paceReading {
            Text(verbatim: Self.paceText(reading))
                .font(.caption.monospacedDigit())
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.black.opacity(0.6), in: Capsule())
                .accessibilityIdentifier("scan.pace")
        }
    }

    /// "turn 9 px · move 4 px · 0.42 rad/s · 0.12 m/s".
    private static func paceText(_ reading: PaceReading) -> String {
        String(
            format: "turn %.0f px · move %.0f px · %.2f rad/s · %.2f m/s",
            reading.turnBlur, reading.moveBlur, reading.turnRate, reading.speed
        )
    }
    #endif

    /// The shutter in the middle, the preset to its right; at accessibility
    /// sizes the preset goes above it.
    @ViewBuilder
    private var shutterRow: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(spacing: 12) {
                presetLabel
                shutter
            }
        } else {
            ZStack {
                shutter
                HStack {
                    Spacer()
                    presetLabel
                }
            }
        }
    }

    private var presetLabel: some View {
        Text(preset.title)
            .font(.subheadline.weight(.semibold))
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .glassSurface(in: Capsule())
            .accessibilityLabel("\(preset.title) preset")
            .accessibilityIdentifier("scan.preset")
    }

    private var shutter: some View {
        Button(action: stop) {
            ShutterLabel(progress: model.elapsed / CaptureLength.minimum)
        }
        .buttonStyle(.plain)
        .disabled(isStopping)
        .accessibilityLabel("Stop and upload")
        .accessibilityValue(secondsToMinimum.map { "\($0) seconds to the minimum" } ?? "")
        .accessibilityIdentifier("scan.stop")
    }

    /// Black until ARKit's camera starts. Debug previews can put a picture
    /// or a bright room there instead, to check the glass over light.
    @ViewBuilder
    private var cameraStandIn: some View {
        #if DEBUG
        switch previewBackdrop {
        case .brightRoom:
            BrightRoom()
        case .picture:
            PreviewPicture()
        case .black:
            Color.black
                .ignoresSafeArea()
        }
        #else
        Color.black
            .ignoresSafeArea()
        #endif
    }

    /// The timer on screen decides: under the minimum, the API would refuse
    /// the video, so ask instead of uploading.
    private func stop() {
        switch CaptureLength.stopAction(after: model.elapsed) {
        case .ask:
            shortStopAt = model.elapsed
            confirmingShortStop = true
        case .upload:
            isStopping = true
            Task { await model.stopAndUpload(preset: preset) }
        }
    }

    /// Whole seconds left to the minimum, rounded up; `nil` once reached.
    private var secondsToMinimum: Int? {
        let left = CaptureLength.minimum - model.elapsed
        return left > 0 ? Int(left.rounded(.up)) : nil
    }

    /// "1:05" for 65 seconds.
    private func clock(_ elapsed: TimeInterval) -> String {
        let seconds = Int(elapsed)
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}

/// The stop button: a red square in a ring that fills to the minimum.
private struct ShutterLabel: View {
    /// Elapsed over the minimum: the ring is full from 1.
    let progress: Double

    @ScaledMetric(relativeTo: .largeTitle) private var size: CGFloat = 84

    private static let ringWidth: CGFloat = 5
    private static let trackOpacity = 0.35
    private static let squareShare: CGFloat = 0.42
    private static let squareCorner: CGFloat = 10

    var body: some View {
        ZStack {
            Circle()
                .stroke(.white.opacity(Self.trackOpacity), lineWidth: Self.ringWidth)
            Circle()
                .trim(from: 0, to: min(max(progress, 0), 1))
                .stroke(.white, style: StrokeStyle(lineWidth: Self.ringWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .animation(.linear(duration: 0.25), value: progress)
            RoundedRectangle(cornerRadius: Self.squareCorner, style: .continuous)
                .fill(Palette.alarm)
                .frame(width: size * Self.squareShare, height: size * Self.squareShare)
        }
        .padding(Self.ringWidth / 2)
        .frame(width: size, height: size)
        .contentShape(Circle())
    }
}

/// Over the camera while ARKit reports excessive motion. The pace bar of
/// the design waits for thresholds tuned on real captures.
private struct SlowDownCard: View {

    @ScaledMetric(relativeTo: .title) private var iconSize: CGFloat = 52
    /// Darker than the other glass: its second line must read over a
    /// bright room.
    private static let shade = Color.black.opacity(0.35)

    var body: some View {
        HStack(spacing: 16) {
            Image(systemName: "arrow.clockwise")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: iconSize, height: iconSize)
                .background(Palette.alarm, in: Circle())
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("Slow down")
                    .font(.title2.bold())
                Text("Turn slowly: 3 to 4 seconds for each turn.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(20)
        .glassSurface(in: RoundedRectangle(cornerRadius: 28, style: .continuous), tint: Self.shade)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("scan.slowDown")
    }
}

// MARK: - Preset names

private extension ScenePreset {
    /// "Fast", for the preset menu and the scan screen.
    var title: String {
        rawValue.capitalized
    }
}

private extension TrackingStatus {
    /// The dot's color: green, yellow or red.
    var color: Color {
        switch quality {
        case .good:
            return Palette.done
        case .limited:
            return Palette.caution
        case .lost:
            return Palette.alarm
        }
    }
}
