import SwiftUI
import Splat3D

// MARK: - Run screens
//
// One screen per RunState: running, paused, failed and complete, which
// RunScreen picks for a capture. RunRow is a capture on the start screen.

/// A screen as an inset grouped list, so its margins and corners are the
/// system's: a navigation title, an optional headline in Hanken, a lead, the
/// scene's ID once it has one, then its sections. Its actions are pinned at
/// the foot, over the list, which scrolls under them.
struct Screen<Content: View, Actions: View>: View {
    /// The navigation bar's title: what the screen is for, or where the run
    /// is, such as "Paused".
    let title: String
    var titleDisplay = NavigationBarItem.TitleDisplayMode.inline
    /// A dot before the scene's ID, for a screen that is a status: Failed.
    var status: DotState?
    var sceneID: String?
    /// Beside a large title, none: the lead follows the title.
    var headline: String?
    let lead: String?
    @ViewBuilder let content: Content
    @ViewBuilder let actions: Actions

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            // A screen with nothing to do, such as Running, has no bar.
            if Actions.self == EmptyView.self {
                list
            } else {
                list.actionBar { actions }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(titleDisplay)
    }

    private var list: some View {
        List {
            // A section's header, not a row: on iOS 26 a row clips its
            // corners, which cut into the first and last letters.
            Section {
            } header: {
                header
                    // From the cards' edge: in line with the large title,
                    // and with the margin the cards have.
                    .listRowInsets(EdgeInsets())
                    .textCase(nil)
            }
            content
        }
        .listStyle(.insetGrouped)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let headline {
                Text(headline)
                    .typeStyle(.display)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let lead {
                // What the screen says: body text in the primary color, not
                // a section header's.
                Text(lead)
                    .font(.body)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let sceneID {
                sceneLine(sceneID)
            }
        }
        .foregroundStyle(.primary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// "Scene a1b2c3d4e5f6". At accessibility sizes the ID goes under the
    /// word: side by side, both broke mid-word.
    private func sceneLine(_ sceneID: String) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
            : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 6))
        return layout {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let status {
                    StatusDot(state: status)
                }
                Text("Scene")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Text(sceneID)
                .typeStyle(.smallData)
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .padding(.top, 2)
    }
}

extension Screen where Actions == EmptyView {
    /// A screen with no actions.
    init(
        title: String,
        titleDisplay: NavigationBarItem.TitleDisplayMode = .inline,
        status: DotState? = nil,
        sceneID: String? = nil,
        headline: String? = nil,
        lead: String?,
        @ViewBuilder content: () -> Content
    ) {
        self.init(
            title: title,
            titleDisplay: titleDisplay,
            status: status,
            sceneID: sceneID,
            headline: headline,
            lead: lead,
            content: content,
            actions: { EmptyView() }
        )
    }
}

/// What a button in a screen's action bar does, under it.
struct ActionNote: View {
    let text: String

    init(_ text: String) {
        self.text = text
    }

    var body: some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// The system's progress bar in the accent, for progress that is moving.
struct RunProgressBar: View {
    /// What is moving, for VoiceOver: "Upload".
    let label: String
    /// 0...1.
    let fraction: Double

    var body: some View {
        ProgressView(value: min(max(fraction, 0), 1))
            .tint(Palette.accent)
            .animation(.easeOut, value: fraction)
            .accessibilityLabel(Text(label))
    }
}

// MARK: - Running

/// A capture on its way: its picture with the stage on it, how far, the
/// four steps, and whether the app can be left. Scan something else goes
/// back to the camera.
///
///   ┌─────────────────────────┐
///   │ picture                 │
///   │ (◌ Training the splats) │
///   └─────────────────────────┘
///   42%          About 9 min left
///   ━━━━━━━━━━━━━──────────────
///   ✓ Uploaded              112 MB
///   ✓ Started on Splat3D's GPUs   Standard
///   ◌ Training the splats      42%
///   ◷ Ready to view
///   ⓘ You can leave the app
struct RunningView: View {
    let title: String
    let progress: RunProgress
    let preset: ScenePreset
    let thumbnail: UIImage?
    let isOnline: Bool
    let onScanAgain: () -> Void

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.colorScheme) private var colorScheme

    private static let percent: Double = 100
    private static let pictureAspect: CGFloat = 1.6
    private static let pictureCorner: CGFloat = 28

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                picture
                if let fraction {
                    numbers(fraction)
                }
                steps
                if !isOnline {
                    offline
                }
                leaving
            }
            .padding(.horizontal, Theme.margin)
            .padding(.top, 8)
            .padding(.bottom, 24)
        }
        .background(Palette.ground)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .actionBar {
            Button(action: onScanAgain) {
                Label("Scan something else", systemImage: "camera")
            }
            .actionStyle(.primary)
            .accessibilityIdentifier("run.scanAgain")
        }
    }

    // MARK: Picture

    /// The scene's thumbnail once the API has one, with the stage on it.
    private var picture: some View {
        ThumbnailPlaceholder(style: .mark)
            .overlay {
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                }
            }
            .aspectRatio(Self.pictureAspect, contentMode: .fit)
            .clipShape(RoundedRectangle(cornerRadius: Self.pictureCorner, style: .continuous))
            .overlay(alignment: .bottomLeading) {
                stageChip
                    .padding(14)
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(stage)
            .accessibilityIdentifier("run.stage")
    }

    /// "◌ Training the splats", on dark glass over the picture; on the
    /// placeholder, the screen's own.
    private var stageChip: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            Text(stage)
                .font(.subheadline.weight(.semibold))
                .lineLimit(2)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .glassSurface(in: Capsule())
        .environment(\.colorScheme, thumbnail == nil ? colorScheme : .dark)
    }

    // MARK: Numbers

    /// "42%" and the time left or the bytes, over a bar. Stacked at
    /// accessibility sizes.
    private func numbers(_ fraction: Double) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline))
            layout {
                Text("\(Int((fraction * Self.percent).rounded(.down)))%")
                    .font(.largeTitle.bold())
                    .monospacedDigit()
                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer()
                }
                if let aside {
                    Text(aside)
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("run.percent")
            RunProgressBar(label: progress.step == .uploading ? "Upload" : "Processing", fraction: fraction)
        }
    }

    /// "About 9 min left" while processing, "48 of 112 MB" while uploading.
    private var aside: String? {
        switch progress.step {
        case .uploading:
            return progress.uploadBytes
        case .processing:
            return progress.timeLeft.map { $0.prefix(1).uppercased() + $0.dropFirst() }
        case .saving, .launching:
            return nil
        }
    }

    // MARK: Steps

    private var steps: some View {
        Card {
            StepRow(name: uploadName, state: state(of: .uploading), detail: uploadDetail)
            Divider().padding(.leading, StepRow.textInset)
            StepRow(
                name: progress.step > .launching ? "Started on Splat3D’s GPUs" : "Starting on Splat3D’s GPUs",
                state: state(of: .launching),
                detail: preset.rawValue.capitalized
            )
            Divider().padding(.leading, StepRow.textInset)
            StepRow(name: processName, state: state(of: .processing), detail: processDetail)
            Divider().padding(.leading, StepRow.textInset)
            StepRow(name: "Ready to view", state: .waiting, detail: nil)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("run.steps")
    }

    private var uploadName: String {
        switch progress.step {
        case .saving:
            return "Saving the capture"
        case .uploading:
            return "Uploading"
        case .launching, .processing:
            return "Uploaded"
        }
    }

    /// The size once it is up; the bytes so far while uploading.
    private var uploadDetail: String? {
        if progress.step > .uploading {
            return progress.bytesTotal.map { $0.formatted(.byteCount(style: .file)) }
        }
        return progress.step == .uploading ? progress.uploadBytes : nil
    }

    /// The stage in words while processing; before, the stage most of the
    /// time goes to. A status this app doesn't know reads "Working".
    private var processName: String {
        guard progress.step == .processing else {
            return SceneStatus.training.displayName
        }
        return progress.status?.displayName ?? "Processing"
    }

    private var processDetail: String? {
        guard progress.step == .processing, let percent = progress.percent else {
            return nil
        }
        return "\(Int(percent))%"
    }

    private func state(of step: RunProgress.Step) -> StepState {
        // Saving is the upload step's start.
        let current = max(progress.step, .uploading)
        if current > step {
            return .done
        }
        guard current == step else {
            return .waiting
        }
        // A ring while there is a measure of how far, a spinner until then.
        switch step {
        case .uploading:
            return .current(progress.uploadFraction.map { .running($0) } ?? .busy)
        case .processing:
            return .current(progress.percent.map { .running($0 / Self.percent) } ?? .busy)
        default:
            return .current(.busy)
        }
    }

    // MARK: Leaving

    /// Training goes on without the app; an upload doesn't.
    private var leaving: some View {
        let uploaded = progress.step >= .launching
        return HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: "info.circle")
                .font(.title3)
                .foregroundStyle(Palette.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                if uploaded {
                    Text("You can leave the app")
                        .font(.headline)
                    Text("Training keeps going. The app catches up when you come back.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Keep the app open until the upload finishes.")
                        .font(.headline)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(18)
        .background(Palette.accent.opacity(0.12), in: RoundedRectangle(cornerRadius: Theme.cardCorner, style: .continuous))
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("run.leaving")
    }

    private var offline: some View {
        Card {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Image(systemName: "wifi.slash")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("You're offline")
                        .font(.headline)
                    Text("A job that started keeps running on the server. Splat3D Capture catches up when you're back online.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
            }
            .padding(18)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Helpers

    private var stage: String {
        switch progress.step {
        case .saving:
            return "Saving the capture"
        case .uploading:
            return "Uploading"
        case .launching:
            return "Starting on Splat3D’s GPUs"
        case .processing:
            return processName
        }
    }

    private var fraction: Double? {
        switch progress.step {
        case .uploading:
            return progress.uploadFraction
        case .processing:
            return progress.percent.map { $0 / Self.percent }
        case .saving, .launching:
            return nil
        }
    }
}

/// Where a step is.
private enum StepState: Equatable {
    case done
    case current(DotState)
    case waiting
}

/// One step of a run: a check, a ring or a clock, the name, and a detail.
private struct StepRow: View {
    let name: String
    let state: StepState
    let detail: String?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .body) private var iconSize: CGFloat = 26

    /// Where a divider between rows starts: past the icon.
    static let textInset: CGFloat = 18 + 26 + 14

    var body: some View {
        HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .firstTextBaseline : .center, spacing: 14) {
            icon
                .frame(width: iconSize, height: iconSize)
            // At accessibility sizes the detail goes under the name, whole.
            let layout = dynamicTypeSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 2))
                : AnyLayout(HStackLayout(alignment: .firstTextBaseline, spacing: 8))
            layout {
                Text(name)
                    .fontWeight(isCurrent ? .semibold : .regular)
                    .foregroundStyle(state == .waiting ? .secondary : .primary)
                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer(minLength: 8)
                }
                if let detail {
                    Text(detail)
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityValue(accessibilityState)
    }

    private var isCurrent: Bool {
        if case .current = state {
            return true
        }
        return false
    }

    @ViewBuilder
    private var icon: some View {
        switch state {
        case .done:
            Image(systemName: "checkmark.circle")
                .font(.title3)
                .foregroundStyle(Palette.done)
                .accessibilityHidden(true)
        case .current(let dot):
            ProgressRing(state: dot)
        case .waiting:
            Image(systemName: "clock")
                .font(.title3)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
    }

    private var accessibilityState: String {
        switch state {
        case .done:
            return "Done"
        case .current:
            return "In progress"
        case .waiting:
            return "Not started"
        }
    }
}

/// Progress as a ring in the accent, filling from twelve o'clock, or a
/// spinner when there's no measure of how far.
struct ProgressRing: View {
    let state: DotState

    private static let lineWidth: CGFloat = 3
    /// The least of the ring that shows, so 0% still reads as started.
    private static let minimumArc = 0.08

    var body: some View {
        Group {
            switch state {
            case .running(let fraction):
                ZStack {
                    Circle()
                        .stroke(Palette.placeholder, lineWidth: Self.lineWidth)
                    Circle()
                        .trim(from: 0, to: min(max(fraction, Self.minimumArc), 1))
                        .stroke(Palette.accent, style: StrokeStyle(lineWidth: Self.lineWidth, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut, value: fraction)
                }
                .padding(Self.lineWidth / 2)
            default:
                ProgressView()
                    .tint(Palette.accent)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Paused

struct PausedView: View {
    let paused: PausedRun
    /// Where the App Store allows it (the US storefront), the screen links
    /// to billing; elsewhere it only says what is missing.
    let showsPurchaseLinks: Bool
    let isOnline: Bool
    let onResume: () -> Void
    let onDiscard: () -> Void

    @State private var confirmingDiscard = false

    /// A connection pause can't resume offline. CaptureRoot resumes it when
    /// the network is back.
    private var waitsForNetwork: Bool {
        paused.cause == .connection && !isOnline
    }

    /// Credits are what's missing, so adding them is the one action.
    private var needsCredits: Bool {
        if case .insufficientCredits = paused.cause {
            return showsPurchaseLinks
        }
        return false
    }

    var body: some View {
        Screen(title: "Paused", sceneID: paused.sceneID, headline: paused.title, lead: paused.detail(showsPurchaseLinks ? .shown : .hidden)) {
            Section {
                FactRow(label: "Stopped at") {
                    Text(stoppedAt)
                }
                FactRow(label: "Charges", layout: .stacked) {
                    Text(paused.charges)
                }
                FactRow(label: "Network") {
                    StatusLabel(state: isOnline ? .done : .failed, text: isOnline ? "Online" : "Offline")
                }
            }
        } actions: {
            if needsCredits {
                Link("Add credits", destination: AppEnvironment.billingURL)
                    .actionStyle(.primary)
                    .accessibilityIdentifier("run.addCredits")
            }
            Button("Resume", action: onResume)
                .actionStyle(needsCredits ? .secondary : .primary)
                .disabled(waitsForNetwork)
                .accessibilityIdentifier("run.resume")
            if waitsForNetwork {
                ActionNote("Resumes by itself when you're back online.")
            }
            if case .queueFull = paused.cause {
                ActionNote("Resumes by itself when another capture here finishes processing.")
            }
            // The plan's monthly limit: billing is where the plan changes.
            if case .quotaExceeded = paused.cause, showsPurchaseLinks {
                Link("Open billing", destination: AppEnvironment.billingURL)
                    .actionStyle(.secondary)
                    .accessibilityIdentifier("run.openBilling")
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                MoreMenu {
                    Button(role: .destructive) {
                        confirmingDiscard = true
                    } label: {
                        Label("Discard capture", systemImage: "trash")
                    }
                    .accessibilityIdentifier("run.discard")
                }
                .accessibilityIdentifier("run.more")
            }
        }
        .confirmationDialog("Discard this capture?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard capture", role: .destructive, action: onDiscard)
        } message: {
            Text("The video and poses on this phone are deleted. A scene already created stays in Scenes.")
        }
    }

    /// The step that stopped. After a relaunch, Splat3D Capture doesn't know,
    /// and resume works it out.
    private var stoppedAt: String {
        guard paused.sceneID != nil else {
            return "Creating the scene"
        }
        guard let phase = paused.phase else {
            return "Unknown: the app closed"
        }
        if phase == .upload {
            return "Upload"
        }
        if phase == .launch {
            return "Launch"
        }
        if phase == .wait {
            return "Processing"
        }
        // A phase this app doesn't know: its raw name is for code.
        return "Unknown"
    }
}

// MARK: - Failed

struct FailedView: View {
    let failed: FailedRun
    let onUploadAgain: () -> Void
    let onProcessAgain: () -> Void
    let onDiscard: () -> Void

    @State private var confirmingDiscard = false

    var body: some View {
        Screen(title: "Failed", status: .failed, sceneID: failed.sceneID, headline: failed.title, lead: failed.detail) {
            if let charges = failed.charges {
                Section {
                    FactRow(label: "Charges", layout: .stacked) {
                        Text(charges)
                    }
                }
            }
        } actions: {
            switch failed.retry {
            case .uploadAgain:
                Button("Upload again", action: onUploadAgain)
                    .actionStyle(.primary)
                    .accessibilityIdentifier("run.uploadAgain")
                ActionNote("Sends the saved capture to a new scene and deletes this one. Nothing is charged until it launches.")
            case .processAgain:
                Button("Process again", action: onProcessAgain)
                    .actionStyle(.primary)
                    .accessibilityIdentifier("run.processAgain")
                ActionNote("Creates a new scene from the saved capture, and charges it.")
            case .impossible:
                EmptyView()
            }

            if failed.retry == .impossible {
                Button("Dismiss", action: onDiscard)
                    .actionStyle(.primary)
                    .accessibilityIdentifier("run.dismiss")
                // Say so, as Upload again does: the scene goes too.
                if failed.leftoverScene == .delete {
                    ActionNote("Also deletes this scene, which was never launched or charged.")
                }
            } else {
                Button("Discard capture", role: .destructive) {
                    confirmingDiscard = true
                }
                .actionStyle(.destructive)
                .accessibilityIdentifier("run.discard")
            }
        }
        // As on Paused: the saved capture can't come back.
        .confirmationDialog("Discard this capture?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard capture", role: .destructive, action: onDiscard)
        } message: {
            Text("The video and poses on this phone are deleted. A scene already created stays in Scenes.")
        }
    }
}

// MARK: - Complete

struct CompleteView: View {
    let scene: SplatScene
    let thumbnail: UIImage?
    let isDeleting: Bool
    let deleteError: String?
    let onDelete: () -> Void
    let onDone: () -> Void

    @State private var confirmingDelete = false

    private static let thumbnailAspect: CGFloat = 4 / 3

    var body: some View {
        Screen(title: "Ready", sceneID: scene.id, headline: "Your scene is ready", lead: scene.displayTitle) {
            // First, where it shows after a delete from the toolbar.
            if let deleteError {
                NoticeCard(tone: .alarm, title: "Couldn't delete", detail: deleteError)
            }

            Section {
                preview
                    .listRowInsets(EdgeInsets())
            }

            // In the order the info sheet opens with.
            Section {
                if let preset = scene.presetName {
                    FactRow(label: "Preset") {
                        Text(preset)
                    }
                }
                // API 1.5.0 on; older APIs send no training time.
                if let training = scene.trainingTime {
                    FactRow(label: "Training") {
                        Text(FactFormat.duration(training))
                    }
                }
                FactRow(label: "Splats") {
                    Text(scene.numGaussians.map(FactFormat.splats) ?? "—")
                        .typeStyle(.data)
                }
                FactRow(label: "Created") {
                    Text(scene.createdAt.formatted(date: .abbreviated, time: .shortened))
                }
            }
        } actions: {
            NavigationLink(value: Route.viewer(scene)) {
                Text("View in 3D")
            }
            .actionStyle(.primary)
            .accessibilityIdentifier("run.viewIn3D")

            Button("Done", action: onDone)
                .actionStyle(.secondary)
                .accessibilityIdentifier("run.done")
            ActionNote("Done takes it off the start screen. It stays in Scenes.")
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if isDeleting {
                    ProgressView()
                        .accessibilityLabel("Deleting the scene")
                } else {
                    MoreMenu {
                        if let viewerURL = scene.viewerURL {
                            Link(destination: viewerURL) {
                                Label("Open on splat-3d.com", systemImage: "safari")
                            }
                            .accessibilityIdentifier("run.openWeb")
                        }
                        Button(role: .destructive) {
                            confirmingDelete = true
                        } label: {
                            Label("Delete scene", systemImage: "trash")
                        }
                        .accessibilityIdentifier("run.delete")
                    }
                    .accessibilityIdentifier("run.more")
                }
            }
        }
        .confirmationDialog("Delete this scene?", isPresented: $confirmingDelete, titleVisibility: .visible) {
            Button("Delete scene", role: .destructive, action: onDelete)
        } message: {
            Text("Its model, video and thumbnail are deleted for good.")
        }
    }

    /// Edge to edge in its section, which rounds it.
    private var preview: some View {
        ThumbnailPlaceholder(style: .mark)
            .overlay {
                if let thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                }
            }
            .aspectRatio(Self.thumbnailAspect, contentMode: .fit)
            .clipped()
    }
}

// MARK: - One capture

/// A capture's screen for its state, pushed from the start screen. It
/// follows the run as it moves on. Discard, Dismiss, Done and a delete take
/// the capture off the start screen, and go back to it.
struct RunScreen: View {
    @ObservedObject var model: CaptureModel
    @ObservedObject var run: CaptureRun
    @ObservedObject var connectivity: Connectivity
    /// The US storefront: links to buy credits may show.
    let showsPurchaseLinks: Bool
    /// Scan something else: back to Home, and into the camera if it can.
    let onScanAgain: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        switch run.state {
        case .running(let progress):
            RunningView(
                title: run.title,
                progress: progress,
                preset: run.preset,
                thumbnail: run.thumbnail,
                isOnline: connectivity.isOnline,
                onScanAgain: onScanAgain
            )
        case .paused(let paused):
            PausedView(
                paused: paused,
                showsPurchaseLinks: showsPurchaseLinks,
                isOnline: connectivity.isOnline,
                onResume: { run.resume() },
                onDiscard: { leave(model.discard) }
            )
        case .failed(let failed):
            FailedView(
                failed: failed,
                onUploadAgain: { run.uploadAgain() },
                onProcessAgain: { run.processAgain() },
                onDiscard: { leave(model.discard) }
            )
        case .complete(let scene):
            CompleteView(
                scene: scene,
                thumbnail: run.thumbnail,
                isDeleting: run.isDeleting,
                deleteError: run.deleteError,
                onDelete: { Task { await delete() } },
                onDone: { leave(model.close) }
            )
        }
    }

    /// Take the capture off the list, and go back.
    private func leave(_ removal: (CaptureRun) -> Void) {
        removal(run)
        dismiss()
    }

    /// On a failed delete the screen stays, and says why.
    private func delete() async {
        guard await model.deleteScene(of: run) else {
            return
        }
        dismiss()
    }
}

/// One capture on the start screen: thumbnail, title, where it is, and a
/// ring or a symbol for its state.
struct RunRow: View {
    @ObservedObject var run: CaptureRun

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let thumbnailSize: CGFloat = 52
    private static let thumbnailCorner: CGFloat = 12
    private static let padding: CGFloat = 16
    private static let spacing: CGFloat = 14
    @ScaledMetric(relativeTo: .body) private var indicatorSize: CGFloat = 30

    /// Where a divider between rows starts: past the thumbnail.
    static let textInset: CGFloat = padding + thumbnailSize + spacing

    var body: some View {
        Group {
            // At accessibility sizes the text goes under the thumbnail and
            // the ring, and takes the row's width.
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 10) {
                    HStack {
                        thumbnail
                        Spacer()
                        indicator
                    }
                    text
                }
            } else {
                HStack(spacing: Self.spacing) {
                    thumbnail
                    text
                    Spacer(minLength: 0)
                    indicator
                }
            }
        }
        .padding(.horizontal, Self.padding)
        .padding(.vertical, 12)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    private var thumbnail: some View {
        ThumbnailPlaceholder(style: .symbol)
            .overlay {
                if let thumbnail = run.thumbnail {
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                }
            }
            .frame(width: Self.thumbnailSize, height: Self.thumbnailSize)
            .clipShape(RoundedRectangle(cornerRadius: Self.thumbnailCorner, style: .continuous))
            .accessibilityHidden(true)
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(run.title)
                .font(.headline)
                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
            Text(run.state.summary)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    /// A ring while it runs; a symbol once it paused, failed or is ready.
    @ViewBuilder
    private var indicator: some View {
        Group {
            switch run.state {
            case .running:
                ProgressRing(state: run.state.dot)
            case .paused:
                Image(systemName: "pause.circle.fill")
                    .resizable()
                    .foregroundStyle(.secondary)
            case .failed:
                Image(systemName: "exclamationmark.circle.fill")
                    .resizable()
                    .foregroundStyle(Palette.alarm)
            case .complete:
                Image(systemName: "checkmark.circle.fill")
                    .resizable()
                    .foregroundStyle(Palette.done)
            }
        }
        .frame(width: indicatorSize, height: indicatorSize)
        .accessibilityHidden(true)
    }
}

extension RunState {

    private static let percent: Double = 100

    /// Where the capture is, as a dot: a ring while there is a measure of
    /// how far.
    var dot: DotState {
        switch self {
        case .running(let progress):
            switch progress.step {
            case .uploading:
                return progress.uploadFraction.map { .running($0) } ?? .busy
            case .processing:
                return progress.percent.map { .running($0 / Self.percent) } ?? .busy
            case .saving, .launching:
                return .busy
            }
        case .paused:
            return .waiting
        case .failed:
            return .failed
        case .complete:
            return .done
        }
    }

    /// Where the capture is, in a few words: "Uploading · 48 of 112 MB",
    /// "Training · 42% · about 9 min left", "Connection lost".
    var summary: String {
        switch self {
        case .running(let progress):
            return Self.summary(of: progress)
        case .paused(let paused):
            // iOS stopped an upload the app was running in the background.
            if paused.cause == .backgrounded, paused.phase == .upload {
                return "Upload paused: open the app to finish"
            }
            return paused.title
        case .failed(let failed):
            return failed.wasRefunded ? "This scene didn't finish. Your credits were refunded." : failed.title
        case .complete:
            return "Ready"
        }
    }

    private static func summary(of progress: RunProgress) -> String {
        switch progress.step {
        case .saving:
            return "Saving"
        case .uploading:
            return ["Uploading", progress.uploadBytes].compactMap { $0 }.joined(separator: " · ")
        case .launching:
            return "Starting"
        case .processing:
            // "Training", not "Training the splats": the row is short.
            let stage = progress.status == .training ? "Training" : progress.status?.displayName ?? "Processing"
            let percent = progress.percent.map { "\(Int($0))%" }
            return [stage, percent, progress.timeLeft].compactMap { $0 }.joined(separator: " · ")
        }
    }
}

extension RunProgress {

    /// The share of the upload sent, once its size is known.
    var uploadFraction: Double? {
        guard let total = bytesTotal, total > 0 else {
            return nil
        }
        return Double(bytesSent) / Double(total)
    }

    /// "48 of 112 MB", "800 KB of 112 MB", or what was sent while the size
    /// is unknown; `nil` before anything is.
    var uploadBytes: String? {
        let sent = bytesSent.formatted(.byteCount(style: .file))
        guard let total = bytesTotal else {
            return bytesSent > 0 ? sent : nil
        }
        let whole = total.formatted(.byteCount(style: .file))

        // The unit once, when both are in it.
        let sentParts = sent.split(whereSeparator: \.isWhitespace)
        let wholeParts = whole.split(whereSeparator: \.isWhitespace)
        if sentParts.count == 2, wholeParts.count == 2, sentParts[1] == wholeParts[1] {
            return "\(sentParts[0]) of \(whole)"
        }
        return "\(sent) of \(whole)"
    }

    /// "about 9 min left", "less than a minute left", from the API's
    /// estimate; `nil` without one.
    var timeLeft: String? {
        guard let eta, eta > 0 else {
            return nil
        }
        let minute: TimeInterval = 60
        guard eta >= minute else {
            return "less than a minute left"
        }
        return "about \(Int((eta / minute).rounded(.up))) min left"
    }
}
