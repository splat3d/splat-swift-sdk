import ARKit
import AuthenticationServices
import SwiftUI

// MARK: - Welcome and sign in
//
// The first screen of a fresh install: a scene's picture, the app's tile and
// name, three rows on what it does, as in Apple's own "What's New" sheets,
// and one button that opens splat-3d.com in the system browser, where the
// user signs in or makes an account. The app gets a key for this device back
// (see AccountSession.swift).
//
//   ┌───────────────────────┐
//   │  picture, fading out  │   WelcomeScene: Saint Patrick's Cathedral, a
//   │        ┌────┐         │   public Splat3D scene's thumbnail
//   └────────┤tile├─────────┘
//            └────┘
//       Splat3D Capture
//    three rows: walk, build, share
//   [ Sign in or create account ]   pinned at the foot
//     With Apple, Google or email…

struct SignInView: View {

    let session: AccountSession
    /// A reason the user is here again, such as a key that was revoked.
    let notice: String?
    var hasLiDAR = ARWorldTrackingConfiguration.supportsSceneReconstruction(.mesh)

    @Environment(\.webAuthenticationSession) private var webAuth
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    /// The picture's share of the screen's height: less at accessibility
    /// sizes, where the text needs the room.
    private static let pictureShare: CGFloat = 0.46
    private static let accessiblePictureShare: CGFloat = 0.24
    private static let tileSize: CGFloat = 92
    private static let tileCorner: CGFloat = 22
    private static let markInset: CGFloat = 11
    /// The tile's ground: the app icon's.
    private static let tileGround = Color(red: 0x16 / 255, green: 0x19 / 255, blue: 0x1B / 255)
    /// Where the picture starts to fade into the ground, from its top.
    private static let fadeStart = 0.55

    private var isSigningIn: Bool {
        session.state == .signingIn
    }

    var body: some View {
        GeometryReader { geometry in
            let share = dynamicTypeSize.isAccessibilitySize ? Self.accessiblePictureShare : Self.pictureShare
            let pictureHeight = geometry.size.height * share

            ScrollView {
                VStack(spacing: 0) {
                    // Room for the picture behind, less half the tile.
                    Color.clear
                        .frame(height: max(pictureHeight - Self.tileSize / 2, 0))
                    VStack(spacing: 28) {
                        tile
                        intro
                        features
                    }
                    .padding(.horizontal, 32)
                    .padding(.bottom, 24)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .background(alignment: .top) {
                picture(height: pictureHeight + geometry.safeAreaInsets.top)
            }
        }
        .background(Palette.plainGround)
        .actionBar {
            // Over the button, where it can't scroll out of sight.
            messages

            Button {
                Task { await session.signIn(using: webAuth) }
            } label: {
                if isSigningIn {
                    ProgressView()
                } else {
                    Text("Sign in or create account")
                }
            }
            .actionStyle(.primary)
            .disabled(isSigningIn)
            .accessibilityIdentifier("signin.signIn")

            ActionNote("With Apple, Google or email on splat-3d.com. New accounts get 100 free credits.")

            Link("Privacy policy", destination: AppEnvironment.privacyURL)
                .font(.footnote)
                .accessibilityIdentifier("signin.privacy")
        }
    }

    /// The scene's picture, fading into the ground at its foot.
    private func picture(height: CGFloat) -> some View {
        Image("WelcomeScene")
            .resizable()
            .scaledToFill()
            .frame(height: height)
            .frame(maxWidth: .infinity)
            .clipped()
            .overlay {
                LinearGradient(
                    stops: [
                        .init(color: Palette.plainGround.opacity(0), location: Self.fadeStart),
                        .init(color: Palette.plainGround, location: 1),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .ignoresSafeArea(edges: .top)
            .accessibilityHidden(true)
    }

    /// The app icon's tile: the mark on its dark ground.
    private var tile: some View {
        RoundedRectangle(cornerRadius: Self.tileCorner, style: .continuous)
            .fill(Self.tileGround)
            .frame(width: Self.tileSize, height: Self.tileSize)
            .overlay {
                Mark()
                    .environment(\.colorScheme, .dark)
                    .padding(Self.markInset)
            }
            .shadow(color: .black.opacity(0.18), radius: 15, y: 10)
            .accessibilityHidden(true)
    }

    private var intro: some View {
        VStack(spacing: 10) {
            Text("Splat3D Capture")
                .font(.largeTitle.bold())
                .accessibilityAddTraits(.isHeader)
            Text("Walk slowly around a room or an object. Get a 3D scene you can explore and share.")
                .font(.body)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var features: some View {
        VStack(alignment: .leading, spacing: 18) {
            FeatureRow(symbol: "figure.walk", title: "Walk slowly around it", detail: "30 seconds or more, on an iPhone with LiDAR")
            FeatureRow(symbol: "icloud.and.arrow.up", title: "Splat3D builds the scene", detail: "On its GPUs, while you scan the next one")
            FeatureRow(symbol: "square.and.arrow.up", title: "Explore it and share it", detail: "In the app, or as a link anyone can open")
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A revoked key, and a phone that can't capture.
    @ViewBuilder
    private var messages: some View {
        if let notice {
            Label(notice, systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline)
                .foregroundStyle(Palette.alarm)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }

        if !hasLiDAR {
            Label(HomeCopy.noLiDAR, systemImage: "info.circle.fill")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// One row on what the app does: a symbol in the accent, a title, a line.
private struct FeatureRow: View {
    let symbol: String
    let title: String
    let detail: String

    @ScaledMetric(relativeTo: .title) private var symbolWidth: CGFloat = 36

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title)
                .foregroundStyle(Palette.accent)
                .frame(width: symbolWidth)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.headline)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
