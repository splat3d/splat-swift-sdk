import Foundation
import Splat3D

// MARK: - Splat3D Integration: Surviving an app restart
//
// SplatClient.resume(sceneID:preset:arkitPoses:lidarPoints:) continues a
// scene from an earlier run of the app without paying twice, but only if it
// gets back exactly what createAndProcess was given: the API hashes the launch
// body. So the capture is written here before the scene is created, and the
// scene ID the moment onSceneCreated passes it. Each capture has its own
// folder, so a scan can start while earlier captures upload or process:
//
//   Application Support/Captures/<UUID>/
//     capture.mp4   the video SplatScanner recorded (needed to upload again),
//                   or an imported capture.insv or capture.zip (Import360)
//     launch.json   ARKit poses and LiDAR points, what the launch resends
//     run.json      preset, title, the scene ID once it exists, and how
//                   the run failed if it did
//
// JSONEncoder writes every Float and Double so it reads back to the same
// value, so the rebuilt launch body matches the original byte for byte.

/// One capture's folder, kept until its scene is done or discarded.
struct CaptureStore {

    /// What the run was started with.
    struct Run: Codable, Equatable {
        /// `nil` until the API has created the scene.
        var sceneID: String?
        let preset: ScenePreset
        let title: String
        let createdAt: Date
        /// Set when the run ended for good: a relaunch shows it again.
        var failure: FailedRun?
        /// The kept file's name when it isn't a scan's capture.mp4: an
        /// imported 360° file. Its extension sets the upload's type.
        var sourceName: String?
    }

    /// What resume must resend exactly.
    struct Launch: Codable {
        /// `nil` for an imported file: it has no ARKit poses.
        let poses: [ARKitPose]?
        let lidarPoints: [[Float]]?
    }

    private static let videoName = "capture.mp4"
    private static let launchName = "launch.json"
    private static let runName = "run.json"

    let directory: URL

    /// The kept file a run uploads: the scan's video, or an imported file.
    func sourceURL(for run: Run) -> URL {
        directory.appendingPathComponent(run.sourceName ?? Self.videoName)
    }

    private var launchURL: URL {
        directory.appendingPathComponent(Self.launchName)
    }

    private var runURL: URL {
        directory.appendingPathComponent(Self.runName)
    }

    /// Keep a fresh capture: moves the recorded video in, and writes the
    /// launch and the run. Replaces any capture kept before.
    func save(video: URL, launch: Launch, run: Run) throws {
        clear()
        let files = FileManager.default
        try files.createDirectory(at: directory, withIntermediateDirectories: true)
        try excludeFromBackup()

        try files.moveItem(at: video, to: sourceURL(for: run))
        try JSONEncoder().encode(launch).write(to: launchURL, options: .atomic)
        try write(run)
    }

    /// Keep an imported 360° file: copies it in (zipping photos), with no
    /// poses to launch with. Replaces any capture kept before; a copy that
    /// fails, e.g. on a full disk, leaves nothing behind.
    func save(imported source: ImportSource, run: Run) throws {
        clear()
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try excludeFromBackup()

            try Import360.copy(source, to: sourceURL(for: run))
            try JSONEncoder().encode(Launch(poses: nil, lidarPoints: nil)).write(to: launchURL, options: .atomic)
            try write(run)
        } catch {
            clear()
            throw error
        }
    }

    /// Record the scene ID, the moment the API has created the scene.
    func saveSceneID(_ sceneID: String?) throws {
        try update { $0.sceneID = sceneID }
    }

    /// Record how the run failed, or `nil` when a new run starts.
    func saveFailure(_ failure: FailedRun?) throws {
        try update { $0.failure = failure }
    }

    /// Change the kept run, if there is one.
    private func update(_ change: (inout Run) -> Void) throws {
        guard var run = loadRun() else {
            return
        }
        change(&run)
        try write(run)
    }

    /// The kept run, or `nil` when there is none (or it can't be read, in
    /// which case nothing can be resumed exactly anyway).
    func loadRun() -> Run? {
        guard let data = try? Data(contentsOf: runURL) else {
            return nil
        }
        return try? JSONDecoder().decode(Run.self, from: data)
    }

    func loadLaunch() throws -> Launch {
        try JSONDecoder().decode(Launch.self, from: Data(contentsOf: launchURL))
    }

    /// Forget the capture: video, launch and run.
    func clear() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func write(_ run: Run) throws {
        try JSONEncoder().encode(run).write(to: runURL, options: .atomic)
    }

    /// A capture is often hundreds of megabytes, and only useful until its
    /// scene is done: keep it out of iCloud backups.
    private func excludeFromBackup() throws {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var folder = directory
        try folder.setResourceValues(values)
    }
}

// MARK: - Every capture on disk

/// The captures kept on this phone, one CaptureStore folder each.
struct CaptureLibrary {

    private static let folderName = "Captures"
    /// Where the one capture lived before there could be several.
    private static let legacyFolderName = "Capture"

    let directory: URL
    /// An earlier version's capture folder, moved in on load.
    var legacyDirectory: URL?

    /// The live library, in Application Support.
    static let live = CaptureLibrary(
        directory: URL.applicationSupportDirectory.appendingPathComponent(folderName, isDirectory: true),
        legacyDirectory: URL.applicationSupportDirectory.appendingPathComponent(legacyFolderName, isDirectory: true)
    )

    /// A folder for a new capture. Nothing is written until it saves.
    func newStore() -> CaptureStore {
        CaptureStore(directory: directory.appendingPathComponent(UUID().uuidString, isDirectory: true))
    }

    /// Every kept capture with its run, newest first. A folder without a
    /// readable run is deleted: a save that never finished, from which
    /// nothing can be resumed exactly.
    func load() -> [(store: CaptureStore, run: CaptureStore.Run)] {
        adoptLegacyCapture()

        let folders = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        var kept: [(store: CaptureStore, run: CaptureStore.Run)] = []
        for folder in folders {
            let store = CaptureStore(directory: folder)
            guard let run = store.loadRun() else {
                store.clear()
                continue
            }
            kept.append((store, run))
        }
        return kept.sorted { $0.run.createdAt > $1.run.createdAt }
    }

    /// Forget every capture, e.g. on sign-out: their scenes stay in Scenes.
    func clear() {
        let files = FileManager.default
        try? files.removeItem(at: directory)
        if let legacyDirectory {
            try? files.removeItem(at: legacyDirectory)
        }
    }

    /// Move an earlier version's capture into a folder of its own here.
    private func adoptLegacyCapture() {
        let files = FileManager.default
        guard let legacyDirectory, files.fileExists(atPath: legacyDirectory.path) else {
            return
        }
        try? files.createDirectory(at: directory, withIntermediateDirectories: true)
        try? files.moveItem(at: legacyDirectory, to: newStore().directory)
    }
}
