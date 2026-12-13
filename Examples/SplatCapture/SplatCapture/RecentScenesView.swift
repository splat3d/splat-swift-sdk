import SwiftUI
import UIKit
import Splat3D

// MARK: - Splat3D Integration: Scenes
//
// SplatClient.listScenePage lists the account's scenes, newest first, each
// with its status. A complete scene opens in SplatKit's viewer; any scene can
// be deleted with SplatClient.deleteScene. Each row's thumbnail comes from
// SplatClient.getSceneThumbnail, which sends the API key. Home shows the
// latest complete ones from the same list (SceneGrid), and See all opens
// the whole list.

/// The account's latest scenes: view, open on the web, delete.
struct RecentScenesView: View {

    @ObservedObject var model: RecentScenesModel
    @State private var pendingDelete: SplatScene?
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        content
            .navigationTitle("Scenes")
            .navigationBarTitleDisplayMode(.inline)
            .task { await model.load() }
            .refreshable { await model.load() }
            .confirmationDialog(
                "Delete \(pendingDelete?.displayTitle ?? "this scene")?",
                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                titleVisibility: .visible,
                presenting: pendingDelete
            ) { scene in
                Button("Delete scene", role: .destructive) {
                    Task { await model.delete(scene) }
                }
            } message: { _ in
                Text("Its model, video and thumbnail are deleted for good.")
            }
    }

    @ViewBuilder
    private var content: some View {
        switch model.state {
        case .loading:
            ProgressView("Loading scenes")
                .tint(Palette.accent)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Palette.ground)

        case .failed(let message):
            centered {
                ContentUnavailableView {
                    Label("Couldn't load scenes", systemImage: "exclamationmark.triangle")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try again") {
                        Task { await model.load() }
                    }
                    .actionStyle(.secondary, width: .fitted)
                    .accessibilityIdentifier("scenes.retry")
                }
            }

        case .loaded(let scenes) where scenes.isEmpty:
            centered {
                ContentUnavailableView(
                    "No scenes yet",
                    systemImage: "square.stack.3d.up",
                    description: Text("Capture one, or create one at splat-3d.com, and it shows here.")
                )
            }

        case .loaded(let scenes):
            List {
                if let deleteError = model.deleteError {
                    NoticeCard(tone: .alarm, title: "Couldn't delete", detail: deleteError)
                }

                Section {
                    ForEach(scenes) { scene in
                        row(scene)
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    /// A message centred on the ground, which scrolls when it doesn't fit,
    /// as at the largest text sizes.
    private func centered<Message: View>(@ViewBuilder _ message: () -> Message) -> some View {
        let message = message()
        return ViewThatFits(in: .vertical) {
            message
            ScrollView {
                message
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Palette.ground)
    }

    /// Only a complete scene has a model to open, so only its row is a link.
    @ViewBuilder
    private func row(_ scene: SplatScene) -> some View {
        Group {
            if scene.isComplete {
                NavigationLink(value: Route.viewer(scene)) {
                    SceneRow(scene: scene, thumbnails: model.thumbnails)
                }
            } else {
                SceneRow(scene: scene, thumbnails: model.thumbnails)
            }
        }
        .accessibilityIdentifier("scenes.scene.\(scene.id)")
        .swipeActions {
            Button("Delete", role: .destructive) {
                pendingDelete = scene
            }
        }
        .contextMenu {
            if scene.isComplete, let viewerURL = scene.viewerURL {
                Link(destination: viewerURL) {
                    Label("Open on splat-3d.com", systemImage: "safari")
                }
            }
            Button(role: .destructive) {
                pendingDelete = scene
            } label: {
                Label("Delete scene", systemImage: "trash")
            }
        }
    }
}

/// One scene: thumbnail, then its title, status, and ID, age and size.
private struct SceneRow: View {
    let scene: SplatScene
    let thumbnails: ThumbnailStore

    private static let thumbnailSize: CGFloat = 56
    private static let thumbnailCorner: CGFloat = 12
    private static let idPrefix = 8

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        // At accessibility sizes the thumbnail goes above the text, which
        // takes the row's width, whole: beside it, words broke mid-word.
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        layout {
            SceneThumbnail(scene: scene, store: thumbnails)
                .frame(width: Self.thumbnailSize, height: Self.thumbnailSize)
                .clipShape(RoundedRectangle(cornerRadius: Self.thumbnailCorner, style: .continuous))

            VStack(alignment: .leading, spacing: 3) {
                Text(scene.displayTitle)
                    .font(.headline)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                StatusLabel(state: scene.status.dot(percent: scene.processingPct), text: statusText)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                details
                    .foregroundStyle(.secondary)
                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
        .accessibilityHint(scene.isComplete ? "Opens the scene in 3D" : "")
    }

    /// "Ready · Standard": the status, then the preset when the API names
    /// one. At accessibility sizes the status alone, which fills its line.
    private var statusText: String {
        guard let preset = scene.presetName, !dynamicTypeSize.isAccessibilitySize else {
            return scene.status.shortName
        }
        return "\(scene.status.shortName) · \(preset)"
    }

    /// "a1b2c3d4 · 2 days ago · 1.94M splats": the ID in mono, the age and
    /// size in words, in the system font. The count as Ready and the info
    /// sheet write it.
    private var details: Text {
        var words = [scene.createdAt.formatted(.relative(presentation: .named))]
        if let count = scene.numGaussians {
            words.append("\(FactFormat.splats(count)) splats")
        }
        let id = TypeStyle.smallData.text(String(scene.id.prefix(Self.idPrefix)), at: dynamicTypeSize)
        let rest = Text(" · " + words.joined(separator: " · ")).font(.caption)
        return Text("\(id)\(rest)")
    }
}

// MARK: - Home's scenes

/// Home's latest complete scenes, the ones that open in 3D, two to a row;
/// one at accessibility sizes. Scenes still processing are in In progress,
/// or in See all.
struct SceneGrid: View {
    @ObservedObject var model: RecentScenesModel
    let limit: Int

    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private static let spacing: CGFloat = 12

    var body: some View {
        switch model.state {
        case .loading:
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 32)

        case .failed:
            Card {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Couldn't load your scenes.")
                        .foregroundStyle(.secondary)
                    Button("Try again") {
                        Task { await model.load() }
                    }
                    .actionStyle(.secondary, width: .fitted)
                    .accessibilityIdentifier("home.scenes.retry")
                }
                .padding(16)
            }

        case .loaded(let scenes):
            let viewable = Array(scenes.filter(\.isComplete).prefix(limit))
            if viewable.isEmpty {
                Card {
                    Text("Your scenes show up here.")
                        .foregroundStyle(.secondary)
                        .padding(16)
                }
                .accessibilityIdentifier("home.scenes.empty")
            } else {
                LazyVGrid(columns: columns, alignment: .leading, spacing: 16) {
                    ForEach(viewable) { scene in
                        NavigationLink(value: Route.viewer(scene)) {
                            SceneTile(scene: scene, thumbnails: model.thumbnails)
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("home.scene.\(scene.id)")
                    }
                }
            }
        }
    }

    private var columns: [GridItem] {
        let count = dynamicTypeSize.isAccessibilitySize ? 1 : 2
        return Array(repeating: GridItem(.flexible(), spacing: Self.spacing, alignment: .top), count: count)
    }
}

/// A scene on Home: its picture, title and who can open it.
private struct SceneTile: View {
    let scene: SplatScene
    let thumbnails: ThumbnailStore

    private static let pictureAspect: CGFloat = 1.1
    private static let corner: CGFloat = 20

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Color.clear
                .aspectRatio(Self.pictureAspect, contentMode: .fit)
                .overlay {
                    SceneThumbnail(scene: scene, store: thumbnails)
                }
                .clipShape(RoundedRectangle(cornerRadius: Self.corner, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(scene.displayTitle)
                    .font(.subheadline.weight(.semibold))
                    .lineLimit(2)
                Text(scene.visibility.title)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
        .accessibilityHint("Opens the scene in 3D")
    }
}

extension SceneVisibility {
    /// The web's words: "Private", "Link", "Public". A value this app
    /// doesn't know shows as the API sends it.
    var title: String {
        switch self {
        case .private:
            return "Private"
        case .link:
            return "Link"
        case .public:
            return "Public"
        default:
            return rawValue.capitalized
        }
    }
}

// MARK: - SceneThumbnail

/// A scene's thumbnail, loaded with the API key. A placeholder shows while it
/// loads, and stays when the scene has none or the load fails.
private struct SceneThumbnail: View {
    let scene: SplatScene
    let store: ThumbnailStore

    @State private var image: UIImage?

    init(scene: SplatScene, store: ThumbnailStore) {
        self.scene = scene
        self.store = store
        // A row scrolled back into view starts with its image, with no
        // flash of the placeholder.
        _image = State(initialValue: store.cached(scene.id))
    }

    var body: some View {
        ThumbnailPlaceholder(style: .symbol)
            .overlay {
                if let image {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                }
            }
            // Runs while the row is on screen. SwiftUI cancels it when the row
            // goes away, and the cancellation stops the request.
            .task(id: scene.id) {
                image = await store.image(for: scene)
            }
    }
}

/// A plain fill with a faint emblem, where a thumbnail will go.
struct ThumbnailPlaceholder: View {

    enum Style {
        /// Mark G·5, which reads only large: the complete screen's picture.
        case mark
        /// A neutral symbol, for a list row's small square.
        case symbol
    }

    let style: Style

    @Environment(\.colorScheme) private var colorScheme

    /// The mark screens its channels on dark grounds, which dims it: it
    /// needs more opacity there to read as faint as on light.
    private static let markOpacity = (light: 0.4, dark: 0.8)
    private static let markInset: CGFloat = 0.28
    private static let symbolScale: CGFloat = 0.4

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            Palette.placeholder
                .overlay {
                    switch style {
                    case .mark:
                        Mark()
                            .padding(side * Self.markInset)
                            .opacity(colorScheme == .dark ? Self.markOpacity.dark : Self.markOpacity.light)
                    case .symbol:
                        Image(systemName: "cube.transparent")
                            .font(.system(size: side * Self.symbolScale, weight: .light))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                }
        }
    }
}

// MARK: - RecentScenesModel

@MainActor
final class RecentScenesModel: ObservableObject {

    enum State {
        case loading
        case loaded([SplatScene])
        case failed(String)
    }

    @Published private(set) var state = State.loading
    @Published private(set) var deleteError: String?

    /// The API's largest page: recent enough, in one request.
    private static let pageSize = 100

    private let client: SplatClient?
    /// The API refused the key (401): the app signs out.
    private let onKeyRejected: @MainActor () -> Void
    #if DEBUG
    private var isPreview = false
    #endif

    /// The rows' thumbnails, loaded through the same client, so with the same key.
    fileprivate let thumbnails: ThumbnailStore

    init(credentials: AccountSession.APICredentials?, onKeyRejected: @escaping @MainActor () -> Void) {
        let client = credentials.map { SplatClient(apiKey: $0.apiKey, baseURL: $0.apiURL) }
        self.client = client
        self.onKeyRejected = onKeyRejected
        thumbnails = ThumbnailStore(client: client)
    }

    func load() async {
        #if DEBUG
        guard !isPreview else {
            return
        }
        #endif
        guard let client else {
            state = .failed("Sign in to see your scenes.")
            return
        }

        do {
            let page = try await client.listScenePage(limit: Self.pageSize)
            state = .loaded(page.scenes)
        } catch is CancellationError {
            // The list went away, or a refresh replaced this load.
        } catch {
            if case SplatError.unauthorized = error {
                onKeyRejected()
            }
            state = .failed(error.localizedDescription)
        }
    }

    /// Put a scene changed elsewhere, such as its visibility in the viewer,
    /// in place of its row.
    func replace(_ scene: SplatScene) {
        guard case .loaded(let scenes) = state else {
            return
        }
        state = .loaded(scenes.map { $0.id == scene.id ? scene : $0 })
    }

    /// Delete a scene and drop its row. A scene still processing is
    /// cancelled first, by the API.
    func delete(_ scene: SplatScene) async {
        guard let client else {
            return
        }
        deleteError = nil
        do {
            try await client.deleteScene(id: scene.id)
        } catch {
            if case SplatError.unauthorized = error {
                onKeyRejected()
            }
            deleteError = error.localizedDescription
            return
        }
        if case .loaded(let scenes) = state {
            state = .loaded(scenes.filter { $0.id != scene.id })
        }
    }

    #if DEBUG
    /// A list in a fixed state, with no client, for PreviewHarness. Its
    /// thumbnails are the pictures given, by scene ID.
    init(previewing state: State, pictures: [String: UIImage] = [:]) {
        client = nil
        onKeyRejected = {}
        thumbnails = ThumbnailStore(client: nil)
        for (id, picture) in pictures {
            thumbnails.keep(picture, for: id)
        }
        self.state = state
        isPreview = true
    }
    #endif
}

// MARK: - ThumbnailStore

/// Loads scene thumbnails with the API key, and keeps the decoded images for
/// as long as the list lives, so scrolling back doesn't fetch them again.
///
/// AsyncImage can't send the key, which the API wants for a private scene's
/// thumbnail. NSCache is thread-safe and SplatClient is Sendable, so the
/// rows' tasks can share one store.
private final class ThumbnailStore: @unchecked Sendable {

    private let client: SplatClient?
    private let images = NSCache<NSString, UIImage>()

    init(client: SplatClient?) {
        self.client = client
    }

    /// The image of a scene loaded before, if memory still holds it.
    func cached(_ sceneID: String) -> UIImage? {
        images.object(forKey: sceneID as NSString)
    }

    #if DEBUG
    /// A picture for a preview's scene, which has no API to load from.
    func keep(_ image: UIImage, for sceneID: String) {
        images.setObject(image, forKey: sceneID as NSString)
    }
    #endif

    /// The scene's thumbnail, from memory or from the API. `nil` when the
    /// scene has none, the request fails or the calling task is cancelled.
    /// Only a loaded image is kept, so a row that failed tries again the next
    /// time it appears.
    func image(for scene: SplatScene) async -> UIImage? {
        if let image = cached(scene.id) {
            return image
        }

        // No thumbnail yet: the request could only answer 404.
        guard scene.thumbnailURL != nil, let client else {
            return nil
        }

        do {
            let data = try await client.getSceneThumbnail(id: scene.id)
            guard let image = UIImage(data: data) else {
                return nil
            }
            images.setObject(image, forKey: scene.id as NSString)
            return image
        } catch {
            return nil
        }
    }
}

extension SplatScene {
    /// The title, or a stand-in for scenes without one.
    var displayTitle: String {
        guard let title, !title.isEmpty else {
            return "Untitled scene"
        }
        return title
    }
}

// MARK: - Statuses in words

extension SceneStatus {

    /// A plain name for the status. The set is open: a stage this app
    /// doesn't know shows as "Working".
    var displayName: String {
        switch self {
        case .uploading:
            return "Waiting for the video"
        case .previewExtracting, .previewGenerating, .previewCompressing:
            return "Making a preview"
        case .previewReady:
            return "Preview ready"
        case .extractingFrames:
            return "Extracting frames"
        case .estimatingPoses, .runningSfm:
            return "Placing the cameras"
        case .training:
            return "Training the splats"
        case .exporting:
            return "Exporting"
        case .compressing:
            return "Compressing"
        case .processing:
            return "Processing"
        case .complete:
            return "Ready"
        case .failed:
            return "Failed"
        case .cancelled:
            return "Cancelled"
        default:
            return "Working"
        }
    }

    /// For the Scenes list: in progress statuses are all "Processing".
    var shortName: String {
        switch self {
        case .complete, .failed, .cancelled:
            return displayName
        case .uploading:
            return "Uploading"
        default:
            return "Processing"
        }
    }

    private static let percent: Double = 100

    func dot(percent: Double?) -> DotState {
        switch self {
        case .complete:
            return .done
        case .failed:
            return .failed
        case .cancelled, .uploading:
            return .waiting
        default:
            return .running((percent ?? 0) / Self.percent)
        }
    }
}
