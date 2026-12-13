import SwiftUI
import UIKit
import Splat3D

// MARK: - Splat3D Integration: Sharing a scene
//
// Who can open a scene is its visibility (API 1.15.0): private (only you),
// link (anyone with the link, out of the gallery) or public (anyone, in the
// gallery). SplatClient.updateScene sets it. As on splat-3d.com, Share link
// and Copy on a private scene make it link-only, so the link opens for
// whoever gets it:
//
//   Share link / Copy ──> the link goes out (share sheet, pasteboard)
//        └─ private? ──> updateScene(visibility: .link)
//                          ├─ done ───> the picker shows Link
//                          └─ failed ─> still Private, and the sheet says so

/// Who can open one scene, and changes to it.
@MainActor
final class SceneShareModel: ObservableObject {

    @Published private(set) var visibility: SceneVisibility
    @Published private(set) var isSaving = false
    /// Why the last change didn't go through.
    @Published private(set) var error: String?

    /// The scene on splat-3d.com, which the link shares.
    let link: URL?

    private let sceneID: String
    private let client: SplatClient?
    /// The API refused the key (401): the app signs out.
    private let onKeyRejected: @MainActor () -> Void
    /// The scene as the API returned it after a change.
    private let onChanged: @MainActor (SplatScene) -> Void
    #if DEBUG
    private var isPreview = false
    #endif

    init(
        scene: SplatScene,
        credentials: AccountSession.APICredentials?,
        onKeyRejected: @escaping @MainActor () -> Void,
        onChanged: @escaping @MainActor (SplatScene) -> Void
    ) {
        sceneID = scene.id
        visibility = scene.visibility
        link = scene.viewerURL
        client = credentials.map { SplatClient(apiKey: $0.apiKey, baseURL: $0.apiURL) }
        self.onKeyRejected = onKeyRejected
        self.onChanged = onChanged
    }

    #if DEBUG
    /// Changes stay on the screen and reach no API, for PreviewHarness.
    convenience init(previewing scene: SplatScene) {
        self.init(scene: scene, credentials: nil, onKeyRejected: {}, onChanged: { _ in })
        isPreview = true
    }
    #endif

    /// Change who can open the scene. The picker shows the new value at
    /// once, and goes back if the API refuses it.
    func set(_ newValue: SceneVisibility) async {
        guard newValue != visibility, !isSaving else {
            return
        }
        #if DEBUG
        if isPreview {
            visibility = newValue
            return
        }
        #endif
        guard let client else {
            return
        }

        let previous = visibility
        visibility = newValue
        error = nil
        isSaving = true
        defer { isSaving = false }

        do {
            let scene = try await client.updateScene(id: sceneID, SceneUpdate(visibility: newValue))
            visibility = scene.visibility
            onChanged(scene)
        } catch {
            visibility = previous
            if case SplatError.unauthorized = error {
                onKeyRejected()
            }
            self.error = "Still \(previous.title.lowercased()): \(error.localizedDescription)"
        }
    }

    /// Share link or Copy went out: a private scene becomes link-only, so
    /// the link opens for whoever gets it.
    func linkWentOut() {
        guard visibility == .private else {
            return
        }
        Task { await set(.link) }
    }
}

// MARK: - The sheet

/// Private, Link or Public; the link with Copy; Share link; Open on
/// splat-3d.com. Over the viewer, at half height.
struct ShareSheet: View {

    @ObservedObject var model: SceneShareModel

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var copied = false

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    picker
                    Text(hint)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("share.hint")
                    if let error = model.error {
                        Label(error, systemImage: "exclamationmark.triangle.fill")
                            .font(.subheadline)
                            .foregroundStyle(Palette.alarm)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("share.error")
                    }
                    if let link = model.link {
                        linkRow(link)
                        actions(link)
                    }
                }
                .padding(.horizontal, Theme.margin)
                .padding(.bottom, 24)
            }
            .background(Palette.ground)
            .navigationTitle("Share")
            .toolbarTitleDisplayMode(.inlineLarge)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    CloseButton { dismiss() }
                        .accessibilityIdentifier("share.close")
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationBackground(Palette.ground)
    }

    // MARK: Who can open it

    /// Segments, or at accessibility sizes, where segments truncate, a row
    /// each, the chosen one checked.
    @ViewBuilder
    private var picker: some View {
        if dynamicTypeSize.isAccessibilitySize {
            Card {
                ForEach(Array(SceneVisibility.allCases.enumerated()), id: \.element) { index, option in
                    if index > 0 {
                        Divider()
                            .padding(.leading, 16)
                    }
                    optionRow(option)
                }
            }
            .disabled(model.isSaving)
        } else {
            Picker("Who can open it", selection: selection) {
                ForEach(SceneVisibility.allCases, id: \.self) { option in
                    Text(option.title)
                        .tag(option)
                }
            }
            .pickerStyle(.segmented)
            .disabled(model.isSaving)
            .accessibilityIdentifier("share.visibility")
        }
    }

    private func optionRow(_ option: SceneVisibility) -> some View {
        Button {
            Task { await model.set(option) }
        } label: {
            HStack(spacing: 12) {
                Label(option.title, systemImage: option.symbol)
                    .foregroundStyle(.primary)
                Spacer()
                if option == model.visibility {
                    Image(systemName: "checkmark")
                        .fontWeight(.semibold)
                        .foregroundStyle(Palette.accent)
                }
            }
            .padding(16)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(option == model.visibility ? .isSelected : [])
        .accessibilityIdentifier("share.option.\(option.rawValue)")
    }

    private var selection: Binding<SceneVisibility> {
        Binding(
            get: { model.visibility },
            set: { newValue in Task { await model.set(newValue) } }
        )
    }

    /// What the choice means, after the web's hints.
    private var hint: String {
        switch model.visibility {
        case .private:
            return "Only you can view it."
        case .link:
            return "Anyone with the link can view it."
        case .public:
            return "Anyone can view it, and it's listed in the gallery."
        default:
            return "Who can view it: \(model.visibility.rawValue)."
        }
    }

    // MARK: The link

    /// "splat-3d.com/tour/c576cc1255a3" and Copy; stacked at accessibility
    /// sizes.
    private func linkRow(_ link: URL) -> some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 12))
        return Card {
            layout {
                Label {
                    Text(Self.shortLink(link))
                        .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                        .truncationMode(.middle)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                } icon: {
                    Image(systemName: "link")
                        .foregroundStyle(.secondary)
                }
                if !dynamicTypeSize.isAccessibilitySize {
                    Spacer(minLength: 0)
                }
                Button(copied ? "Copied" : "Copy") {
                    UIPasteboard.general.url = link
                    copied = true
                    model.linkWentOut()
                }
                .fontWeight(.semibold)
                .foregroundStyle(Palette.accent)
                .accessibilityIdentifier("share.copy")
            }
            .padding(16)
        }
    }

    private func actions(_ link: URL) -> some View {
        VStack(spacing: 12) {
            ShareLink(item: link) {
                Label("Share link", systemImage: "square.and.arrow.up")
            }
            .actionStyle(.primary)
            // Alongside the share sheet opening, as Copy does.
            .simultaneousGesture(TapGesture().onEnded { model.linkWentOut() })
            .accessibilityIdentifier("share.shareLink")

            Link(destination: link) {
                Label("Open on splat-3d.com", systemImage: "safari")
            }
            .actionStyle(.secondary)
            .accessibilityIdentifier("share.openWeb")
        }
        .padding(.top, 8)
    }

    /// The link without its scheme: "splat-3d.com/tour/c576cc1255a3".
    private static func shortLink(_ link: URL) -> String {
        let text = link.absoluteString
        guard let scheme = link.scheme else {
            return text
        }
        return String(text.dropFirst(scheme.count + "://".count))
    }
}

extension SceneVisibility {
    /// The symbol beside the name: a lock, a link, a globe.
    var symbol: String {
        switch self {
        case .private:
            return "lock"
        case .link:
            return "link"
        default:
            return "globe"
        }
    }
}
