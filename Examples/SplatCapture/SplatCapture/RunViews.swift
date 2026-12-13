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

struct RunningView: View {
    let progress: RunProgress
    let thumbnail: UIImage?
    let isOnline: Bool

    private static let percent: Double = 100
    private static let previewHeight: CGFloat = 200

    var body: some View {
        Screen(title: "Running", sceneID: progress.sceneID, headline: title, lead: lead) {
            Section {
                StepRow(name: "Save capture", state: state(of: .saving), detail: progress.step > .saving ? .words("Done") : nil)
                StepRow(name: "Upload", state: state(of: .uploading), detail: uploadDetail)
                StepRow(name: "Launch", state: state(of: .launching), detail: launchDetail)
                StepRow(name: "Process", note: processNote, state: state(of: .processing), detail: processDetail)
                StepRow(name: "Ready", state: .waiting, detail: nil)
            } footer: {
                if let fraction {
                    RunProgressBar(label: progress.step == .uploading ? "Upload" : "Processing", fraction: fraction)
                        .padding(.top, 4)
                }
            }

            if !isOnline {
                NoticeCard(
                    tone: .neutral,
                    title: "You're offline",
                    detail: "A job that started keeps running on the server. Splat Capture catches up when you're back online."
                )
            }

            if let thumbnail {
                Section("Preview") {
                    // Edge to edge: the list rounds it with the section.
                    Image(uiImage: thumbnail)
                        .resizable()
                        .scaledToFill()
                        .frame(maxWidth: .infinity)
                        .frame(height: Self.previewHeight)
                        .clipped()
                        .listRowInsets(EdgeInsets())
                        .accessibilityLabel("Preview of the scene")
                }
            }
        }
    }

    private var title: String {
        switch progress.step {
        case .saving:
            return "Saving the capture"
        case .uploading:
            return "Uploading"
        case .launching:
            return "Starting processing"
        case .processing:
            return "Processing"
        }
    }

    private var lead: String {
        switch progress.step {
        case .saving, .uploading:
            return "Keep Splat Capture open until the upload is done; you can scan something else meanwhile. If you leave, it pauses, and picks up when you're back."
        case .launching:
            return "Splat3D checks the upload and starts a GPU job. A launch sent twice is still charged once."
        case .processing:
            return "This runs on Splat3D's GPUs. You can scan something else, or leave the app: it checks in again when you come back."
        }
    }

    private func state(of step: RunProgress.Step) -> DotState {
        if progress.step > step {
            return .done
        }
        guard progress.step == step else {
            return .waiting
        }
        // A ring while there is a measure of how far, a spinner until then.
        switch step {
        case .uploading:
            return progress.uploadFraction.map { .running($0) } ?? .busy
        case .processing:
            return progress.percent.map { .running($0 / Self.percent) } ?? .busy
        default:
            return .busy
        }
    }

    private var fraction: Double? {
        switch progress.step {
        case .uploading:
            return progress.uploadFraction
        case .processing:
            return progress.percent.map { $0 / Self.percent }
        default:
            return nil
        }
    }

    private var uploadDetail: StepDetail? {
        if progress.step > .uploading {
            return .words("Done")
        }
        guard progress.step == .uploading else {
            return nil
        }
        return progress.uploadBytes.map { .data($0) } ?? .words("Starting")
    }

    private var launchDetail: StepDetail? {
        if progress.step > .launching {
            return .words("Accepted")
        }
        return progress.step == .launching ? .words("Sending") : nil
    }

    /// The status in words; any status the app doesn't know reads "Working".
    private var processNote: String? {
        progress.step == .processing ? progress.status?.displayName : nil
    }

    /// The percent, "42%", once the API sends one. The status is in the
    /// note, in words: the API's own name for it is for code, not people.
    private var processDetail: StepDetail? {
        guard progress.step == .processing, let percent = progress.percent else {
            return nil
        }
        return .data("\(Int(percent))%")
    }
}

/// A step's detail, beside its name: words in the system font, numbers in
/// mono.
private enum StepDetail {
    /// "Done", "Sending".
    case words(String)
    /// "48 MB of 112 MB", "42%".
    case data(String)
}

/// One step of a run: dot, name, optional note, and a detail.
private struct StepRow: View {
    let name: String
    var note: String?
    let state: DotState
    let detail: StepDetail?

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // At accessibility sizes the dot sits by the name: centred, it fell
        // beside whichever line of the stacked note and detail was midway.
        HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .firstTextBaseline : .center, spacing: 10) {
            StatusDot(state: state)
            VStack(alignment: .leading, spacing: 2) {
                Text(name)
                    .foregroundStyle(state == .waiting ? .secondary : .primary)
                if let note {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                // At accessibility sizes there is no room beside the name:
                // the detail goes under it, whole.
                if dynamicTypeSize.isAccessibilitySize, let detail {
                    detailText(detail)
                }
            }
            Spacer(minLength: 8)
            if !dynamicTypeSize.isAccessibilitySize, let detail {
                detailText(detail)
                    .lineLimit(1)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private func detailText(_ detail: StepDetail) -> some View {
        switch detail {
        case .words(let words):
            Text(words)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        case .data(let data):
            Text(data)
                .typeStyle(.data)
                .foregroundStyle(.secondary)
        }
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
            }
            Button("Resume", action: onResume)
                .actionStyle(needsCredits ? .secondary : .primary)
                .disabled(waitsForNetwork)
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
                }
            }
        }
        .confirmationDialog("Discard this capture?", isPresented: $confirmingDiscard, titleVisibility: .visible) {
            Button("Discard capture", role: .destructive, action: onDiscard)
        } message: {
            Text("The video and poses on this phone are deleted. A scene already created stays in Scenes.")
        }
    }

    /// The step that stopped. After a relaunch, Splat Capture doesn't know,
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
                ActionNote("Sends the saved capture to a new scene and deletes this one. Nothing is charged until it launches.")
            case .processAgain:
                Button("Process again", action: onProcessAgain)
                    .actionStyle(.primary)
                ActionNote("Creates a new scene from the saved capture, and charges it.")
            case .impossible:
                EmptyView()
            }

            if failed.retry == .impossible {
                Button("Dismiss", action: onDiscard)
                    .actionStyle(.primary)
                // Say so, as Upload again does: the scene goes too.
                if failed.leftoverScene == .delete {
                    ActionNote("Also deletes this scene, which was never launched or charged.")
                }
            } else {
                Button("Discard capture", role: .destructive) {
                    confirmingDiscard = true
                }
                .actionStyle(.destructive)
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

            Button("Done", action: onDone)
                .actionStyle(.secondary)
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
                        }
                        Button(role: .destructive) {
                            confirmingDelete = true
                        } label: {
                            Label("Delete scene", systemImage: "trash")
                        }
                    }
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

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        switch run.state {
        case .running(let progress):
            RunningView(progress: progress, thumbnail: run.thumbnail, isOnline: connectivity.isOnline)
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

/// One capture on the start screen: thumbnail, title, and where it is.
struct RunRow: View {
    @ObservedObject var run: CaptureRun

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let thumbnailSize: CGFloat = 56
    private static let thumbnailCorner: CGFloat = 12

    var body: some View {
        // At accessibility sizes the thumbnail goes above the text, as in
        // Scenes.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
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

            VStack(alignment: .leading, spacing: 3) {
                Text(run.title)
                    .font(.headline)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                StatusLabel(state: run.state.dot, text: run.state.summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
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

    /// Where the capture is, in a few words: "Uploading · 48 MB of 112 MB",
    /// "Training · 42%", "Connection lost".
    var summary: String {
        switch self {
        case .running(let progress):
            return Self.summary(of: progress)
        case .paused(let paused):
            return paused.title
        case .failed(let failed):
            return failed.title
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
            return "Starting processing"
        case .processing:
            let stage = progress.status?.displayName ?? "Processing"
            guard let percent = progress.percent else {
                return stage
            }
            return "\(stage) · \(Int(percent))%"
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

    /// "48 MB of 112 MB", or what was sent while the size is unknown;
    /// `nil` before anything is.
    var uploadBytes: String? {
        let sent = bytesSent.formatted(.byteCount(style: .file))
        guard let total = bytesTotal else {
            return bytesSent > 0 ? sent : nil
        }
        return "\(sent) of \(total.formatted(.byteCount(style: .file)))"
    }
}
