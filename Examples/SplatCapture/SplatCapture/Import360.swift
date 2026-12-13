import Foundation
import UniformTypeIdentifiers

// MARK: - Splat3D Integration: 360° camera files
//
// An Insta360 camera writes each clip as one .insv (both lenses, a video
// track each) and each photo as one .insp. Splat3D trains either as a 360°
// scene. Files reach the phone from the camera's card (a USB-C card reader
// shows in Files), AirDrop, or any app that shares them:
//
//   picked in Files                  kept as        uploaded as
//   ───────────────────────────────  ─────────────  ─────────────────
//   one .insv                   ──▶  capture.insv   video/x-insv
//   10 or more .insp            ──▶  capture.zip    application/zip
//   one .zip                    ──▶  capture.zip    application/zip
//
// The files are copied into CaptureStore before the scene is created, so a
// run the app is killed in can upload again from its own copy.

/// What a pick of files uploads as.
enum ImportSource: Equatable {
    /// One Insta360 video.
    case video(URL)
    /// Insta360 photos, zipped into one upload.
    case photos([URL])
    /// A zip someone already made, e.g. with Compress in Files.
    case zip(URL)
}

/// Why a pick of files can't be uploaded, worded for the start screen.
struct ImportRefusal: Error, Equatable {
    let title: String
    let detail: String
}

enum Import360 {

    static let videoExtension = "insv"
    static let photoExtension = "insp"
    static let zipExtension = "zip"

    /// The fewest .insp a 360° photo set launches with: the API's
    /// MIN_LAUNCH_360_PHOTOS (packages/core preflight.ts).
    static let minimumPhotos = 10

    /// Declared in Info.plist (UTImportedTypeDeclarations), so Files offers them.
    static let videoType = UTType(filenameExtension: videoExtension, conformingTo: .movie) ?? .movie
    static let photoType = UTType(filenameExtension: photoExtension, conformingTo: .image) ?? .image

    /// What the file picker lets through. `source(for:)` decides the rest.
    static let pickableTypes: [UTType] = [videoType, photoType, .zip]

    private static let whatToPick = "Pick one Insta360 video (.insv), \(minimumPhotos) or more Insta360 photos (.insp), or one zip."

    /// What `urls` upload as, or why they can't be.
    static func source(for urls: [URL]) throws -> ImportSource {
        let extensions = Set(urls.map { $0.pathExtension.lowercased() })

        // One kind of file at a time: a video and photos are two scenes.
        guard extensions.count == 1, let kind = extensions.first else {
            throw ImportRefusal(title: "Pick one kind of file", detail: whatToPick)
        }

        switch kind {
        case videoExtension, zipExtension:
            guard urls.count == 1, let file = urls.first else {
                throw ImportRefusal(title: "One file at a time", detail: "Each video or zip is its own scene. \(whatToPick)")
            }
            return kind == videoExtension ? .video(file) : .zip(file)
        case photoExtension:
            guard urls.count >= minimumPhotos else {
                throw ImportRefusal(
                    title: "Pick at least \(minimumPhotos) photos",
                    detail: "A 360° photo set needs \(minimumPhotos) or more .insp photos taken around the space. You picked \(urls.count)."
                )
            }
            return .photos(urls)
        default:
            throw ImportRefusal(title: "Splat3D Capture can't upload this file", detail: whatToPick)
        }
    }

    /// The name the kept copy gets. Its extension sets the upload's type.
    static func keptName(for source: ImportSource) -> String {
        switch source {
        case .video:
            return "capture.\(videoExtension)"
        case .photos, .zip:
            return "capture.\(zipExtension)"
        }
    }

    /// The scene's title: the file's name, or how many photos.
    static func title(for source: ImportSource) -> String {
        switch source {
        case .video(let file), .zip(let file):
            return file.deletingPathExtension().lastPathComponent
        case .photos(let files):
            return "\(files.count) 360° photos"
        }
    }

    // MARK: Copying

    /// A file shared to the app arrives as a copy in Documents/Inbox. Once it
    /// is kept, or refused, that copy is only taking space: delete it.
    static func removeInboxCopies(_ urls: [URL]) {
        let inbox = URL.documentsDirectory.appendingPathComponent("Inbox", isDirectory: true).standardizedFileURL.path
        for url in urls where url.standardizedFileURL.path.hasPrefix(inbox + "/") {
            try? FileManager.default.removeItem(at: url)
        }
    }

    /// Copy `source` to `destination`: the file itself, or the photos zipped.
    /// Runs off the main actor: a clip is often several gigabytes.
    static func copy(_ source: ImportSource, to destination: URL) throws {
        switch source {
        case .video(let file), .zip(let file):
            try copyFile(file, to: destination)
        case .photos(let files):
            try zipPhotos(files, to: destination)
        }
    }

    /// Copy one picked file, inside the access Files grants to it.
    private static func copyFile(_ file: URL, to destination: URL) throws {
        // A file shared to the app is already in its Inbox and needs no access.
        let granted = file.startAccessingSecurityScopedResource()
        defer {
            if granted {
                file.stopAccessingSecurityScopedResource()
            }
        }
        try FileManager.default.copyItem(at: file, to: destination)
    }

    /// Copy the photos into a folder, then zip the folder to `destination`.
    /// The pipeline finds .insp files at any depth, so the folder the zip
    /// keeps around them is harmless.
    private static func zipPhotos(_ files: [URL], to destination: URL) throws {
        let manager = FileManager.default
        let folder = destination.deletingLastPathComponent().appendingPathComponent("photos", isDirectory: true)
        try? manager.removeItem(at: folder)
        try manager.createDirectory(at: folder, withIntermediateDirectories: true)
        defer {
            try? manager.removeItem(at: folder)
        }

        // Two cards can both hold an IMG_001.insp: number the copies.
        for (index, file) in files.enumerated() {
            let name = String(format: "%04d_%@", index, file.lastPathComponent)
            try copyFile(file, to: folder.appendingPathComponent(name))
        }
        try zip(folder: folder, to: destination)
    }

    /// Zip a folder as Compress in Files does: NSFileCoordinator writes a zip
    /// of a folder when asked to read it for uploading. The zip is deleted
    /// when the block returns, so it is moved out inside it.
    private static func zip(folder: URL, to destination: URL) throws {
        var coordinationError: NSError?
        var moveError: Error?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: .forUploading, error: &coordinationError) { zipped in
            do {
                try FileManager.default.moveItem(at: zipped, to: destination)
            } catch {
                moveError = error
            }
        }

        if let error = coordinationError ?? moveError {
            throw error
        }
    }
}
