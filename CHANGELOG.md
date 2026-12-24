# Changelog

All notable changes to Splat3D. Versions follow [Semantic Versioning](https://semver.org).

## Unreleased

### Added

- An Insta360 `.insv` file uploads as `video/x-insv`, in the create request's
  `content_type` and the upload's `Content-Type`. The extension is matched
  without regard to case; every other file stays `video/mp4`.
- A `.zip` passed to `createAndProcess` uploads as `application/zip`, so a set
  of photos, Insta360 `.insp` photos included, can be sent as one scene.
- `SceneVisibility` (`.private`, `.link`, `.public`; open, so a value the API
  adds later decodes), `SplatScene.visibility` and `SceneUpdate.visibility`,
  for API 1.15.0's link-only scenes, and a `visibility:` argument on
  `SplatScene`'s initializer. A server without `visibility` reads as
  `.public` or `.private` from `is_public`.

### Deprecated

- `SceneUpdate.isPublic` and `SceneUpdate(title:address:description:isPublic:)`:
  use `visibility`. An update sends one of the two, never both, which the API
  refuses: setting one replaces the other.

### Fixed

- `createAndProcess` and `resume` throw `SplatError.requestFailed`, not
  `SplatError.interrupted`, when the API refuses the uploaded file at launch:
  422 `source_unusable` or 413 `payload_too_large`. Every `resume` met the
  same refusal. Code that read these from an interruption's `underlying`
  reads them from `requestFailed`, and the scene's ID from `onSceneCreated`.

## 1.1.0

### Added

- `SplatScene.estimatedTimeRemaining`: the API's `eta_seconds`, an estimate of the
  time left while a scene processes. `nil` otherwise and from older APIs.

## 1.0.0

### Breaking changes

- The module, package and product are now `Splat3D`, formerly `SplatKit`.
  Another SwiftPM package ships a `SplatKit` module, and an app can't import
  two modules with one name. Type names don't change. To migrate:
  - `.product(name: "SplatKit", package: "splat-swift-sdk")` →
    `.product(name: "Splat3D", package: "splat-swift-sdk")`
  - `import SplatKit` → `import Splat3D`
  - In an Xcode project, replace the linked SplatKit product with Splat3D
    under the target's Frameworks, Libraries, and Embedded Content.
- `Scene` is renamed `SplatScene`. SwiftUI and RealityKit declare `Scene`
  too, so a file that imported either beside SplatKit couldn't use the name
  unqualified: an app's `var body: some Scene` failed to compile there.
  Write `SplatScene` wherever you name the type. There is no `Scene` alias,
  because an alias would keep the ambiguity.
- HTTP errors carry a `SplatError.APIError` with the HTTP status, the API's
  error `code`, `message`, `requestID` and `retryAfter`, and `.serverError` is
  renamed `.requestFailed`. It covers the same statuses as before (every
  failure except 401, 404 and 429, including 4xx such as `conflict`), but its
  old name suggested 5xx only. The old name is removed rather than narrowed,
  so code that relied on it fails to compile instead of silently missing
  errors.
  - `.notFound(let message)` → `.notFound(let error)`, then `error.message`
  - `.serverError(let code, let message)` → `.requestFailed(let error)`,
    then `error.statusCode` and `error.message`
  - Patterns without bindings, such as `catch SplatError.unauthorized`, still
    compile. Constructing these cases needs a payload:
    `.unauthorized(SplatError.APIError(statusCode: 401, message: "…"))`.
- `SplatScanner` failures throw the new `.captureFailed(Error)`, carrying the
  recorder's own error (e.g. an `AVError` when storage runs out) when there is
  one. They were `.serverError(0, …)`, which compiles no more, and a failed
  video file was `.uploadFailed`, which **still compiles but stops matching**
  around `scanner.stop()`.
- `createScene` returns `(sceneID:uploadURL:)`, matching `sceneID` elsewhere.
  `result.sceneId` no longer compiles; destructuring is unaffected.
- Requests that never produce an HTTP response now throw `URLError`
  (`.badURL`, `.badServerResponse`) instead of `SplatError.serverError(0, …)`.
  An unparseable upload URL from `createScene` throws
  `SplatError.decodingError`.
- `SceneStatus` is a `RawRepresentable` struct instead of an enum, so the API
  can add pipeline stages without another source break. It names every
  status the API reports, including `previewReady`, `estimatingPoses` and the
  `preview*` stages, and a stage it doesn't name keeps its raw value. What
  changes for existing code:
  - `switch`es need a plain `default`; one with `@unknown default` no longer
    compiles.
  - `SceneStatus(rawValue:)` no longer returns an optional.
  - Interpolating a status (`"\(status)"`) prints its API value,
    `extracting_frames`, instead of the case name `extractingFrames`. Logs,
    analytics keys or saved state built that way **still compile but change**.
  - `allCases` has 15 members in pipeline order instead of 10, and grows when
    a stage is named, so don't index into it.
- Splat3D needs Swift 5.10 (Xcode 15.3): `SplatScanner` uses
  `nonisolated(unsafe)`. The manifest's tools version says so.
- Once `createAndProcess` has created the scene, a failure that leaves the
  outcome open (network errors, a timeout, cancellation, a launch refused for
  want of credits) is thrown as `SplatError.interrupted(Interruption)`.
  Continue it with `resume(_:)`. Errors no resume can get past are thrown as
  themselves:
  - `.processingFailed`: the server failed the scene, including a launch it
    failed. Rarely a job the stale-job sweep failed still completes, so check
    `getScene` before starting over.
  - `.cancelled`.
  - `.notFound`: the scene was deleted, as a replay of its launch confirms.
  - `.uploadFailed` for a capture that is missing or empty.
  - `.requestFailed` when storage refuses the upload URL, or the API refuses
    the launch request itself (400).

  **Around `createAndProcess`, these catches still compile but no longer see
  the errors `.interrupted` carries:**
  - `catch is CancellationError`: a cancelled task arrives as `.interrupted`
    with `underlying` `CancellationError`. SwiftUI `.task` code that ignores
    cancellation should match
    `SplatError.interrupted(let i) where i.underlying is CancellationError`.
    Cancelled while the scene is still being created, it is a plain
    `CancellationError`, and the API may have created the scene anyway:
    `allScenes` lists it.
  - `catch let error as URLError`, including `URLError.cancelled`.
  - `catch SplatError.uploadFailed`, `.unauthorized`, `.notFound`,
    `.rateLimited`, `.requestFailed`, `.decodingError` and `.timeout`.
  Match `.interrupted` and inspect `interruption.underlying` instead.
  Exhaustive `switch`es over `SplatError` must also handle `.interrupted` and
  `.notStarted`.
- Progress callbacks (`onProgress` on `createAndProcess`, `waitForScene` and
  `resume`) are `@MainActor @Sendable` and **run on the main actor**; before,
  they ran on the concurrency pool. What breaks:
  - A callback written in an actor that uses the actor's state **no longer
    compiles**, in Swift 5 mode too, since it runs on the main actor, not the
    actor's. Hop back explicitly, e.g. `Task { await self.record(pct) }`.
  - Code that blocks the main thread until the call returns, such as a
    command-line tool waiting on a `DispatchSemaphore`, **hangs at the first
    callback**. Await the call instead, e.g. from an `async` `main`.
  - A stored closure that isn't `@Sendable` converts with a warning in Swift 5
    mode, and is an error in Swift 6 mode.
  - Slow work in the callback blocks the main thread.
  A closure literal written in main-actor code compiles as before, and now
  also in Swift 6 mode, where it didn't.
- A cancelled task throws `CancellationError` from every call. It used to
  surface as `URLError.cancelled` from a request, or as
  `.uploadFailed(URLError.cancelled)` from an upload, so
  `catch let error as URLError where error.code == .cancelled` **still
  compiles but stops matching**.
- `processScene` returns a `SceneLaunch`, the API's acknowledgement (scene ID,
  status, message, idempotency key), instead of a `Scene` read after the
  launch. That read could fail after the launch was already charged, and
  report a paid launch as an error. `launch.status` still compiles; read the
  scene with `getScene` or `waitForScene`.
- `processScene` sends `Idempotency-Key: process-<scene ID>` unless you pass
  one, so repeating it for a scene replays the launch. A scene launched with
  another key, or with none, answers a repeat with `conflict` (409).
- `waitForScene` throws the new `.notStarted` for a scene still `uploading` on
  two polls in a row, where no job exists. It used to poll it until the
  timeout.
- The default polling timeout is 165 minutes instead of 20. The API fails a
  job still processing after 150 minutes and checks every 10, so 20 minutes
  gave up on jobs that were still running.

### Added

- Automatic retries for reads and `processScene`: network failures, 5xx and
  rate limits, up to 3 retries with exponential backoff and jitter, honouring
  a `Retry-After` of up to 60 seconds. A used-up quota and other writes are
  never retried.
- `processScene(…, idempotencyKey:)` and `SceneLaunch`. Every launch sends an
  `Idempotency-Key`, `process-<scene ID>` by default, and reuses it on retries.
- `SplatClient.Configuration` (`requestTimeout`, `pollingInterval`,
  `pollingTimeout`, `maxRetries`) and `init(apiKey:baseURL:session:configuration:)`.
- `resume(_:onProgress:)` continues an interrupted `createAndProcess` without
  paying again. It launches with the identical request (the API hashes
  `enable_lod` and `lidar_points`, so a hand-rebuilt launch could 409 or drop
  them), which the API replays if the launch went through, and uploads again
  only if the API answers that the upload never arrived.
- `resume(sceneID:preset:arkitPoses:lidarPoints:onProgress:)` continues a
  scene after an app restart, from its saved ID and the same preset and
  capture, rebuilding the same request. Every argument that shapes the launch
  is required, `nil` included, so leaving one out can't launch another job.
- `onSceneCreated` on `createAndProcess`: the scene ID as soon as the scene
  exists, before anything is charged, so an app killed mid-wait can resume it.
- `waitForScene(id:onProgress:)` to pick up a launched scene. It keeps polling
  through network failures, 5xx and rate limits until its deadline; once it
  has read the scene, it also rides out 401 and 404 for five minutes, which
  the API returns when its database blips. After the deadline it looks once
  more, and again if that look fails.
- `SplatError.Interruption` (with `Phase`), `SplatError.notStarted`, and
  public initializers for `SceneLaunch` and `Interruption`. Printing an
  interruption shows its scene, phase, key and cause, never the presigned
  upload URL or the capture.
- `updateScene(id:_:)` with `SceneUpdate`, `retrainScene(id:preset:)`,
  `cancelScene(id:)`, `downloadScene(id:format:)` with `ModelFormat`,
  `getSceneThumbnail(id:)`, and `getUsage()` with `Usage`. The SDK now covers
  all eleven operations of the public API.
- `listScenePage(cursor:limit:)` returns one page with `nextCursor` and
  `hasMore`; `allScenes(pageSize:)` walks every page as a `SceneSequence`. A
  cancelled task ends the walk with `CancellationError`, so a finished loop
  always saw every scene.
- `ModelFormat`, an open set like `SceneStatus`, for downloads and
  `SplatScene.format`. A format the API adds later keeps its name, and a
  download of it gets that file extension.
- `ModelFormat.spz`, so `downloadScene(id:format:)` can ask for SPZ, the
  compressed format that native renderers load. Older scenes, and scenes whose
  SPZ conversion failed, have none, and the call throws `.notFound` for them.
  The API never sends another format in its place.
- Public initializers on `ScenePage`, `Usage` and `Usage.Limits` for test
  doubles.
- `SplatError.apiError` reads the failed response behind any HTTP error.
  Error descriptions include the request ID.
- `SceneStatus.isTerminal`.
- `lidarPoints` on `processScene` and `createAndProcess`, and
  `CaptureResult.lidarPoints` from `SplatScanner` on LiDAR devices.
- `SplatScanner.session` and `totalFrameCount` for live preview UIs.
- `SplatScene` decodes `processingError`, `viewerURL`, `downloadURL` and
  `format` from the API, and unknown statuses decode instead of failing.
- `SplatScene` decodes the scene details API 1.5.0 adds: `preset`,
  `psnr`, `trainingTime` (seconds of GPU training), `processingStartedAt`,
  `processingCompletedAt` and `modelSizes` (bytes of the SPZ, SOG and PLY
  files). Older APIs don't send them, so they read `nil`. `preset` is a
  `SplatScene.Preset`, an open set like `SceneStatus` that has `.custom`,
  which `ScenePreset` lacks because retrain refuses it. The memberwise
  initializer takes the details as trailing parameters with defaults, so
  existing calls compile.
- `SplatScene` decodes the quality metrics API 1.3.0 already sends:
  `psnrHoldout` and `ssimHoldout`, measured on photos kept out of training
  (`nil` for `fast` scenes, which hold none out), and `ssim`, measured on
  the training photos. They are trailing memberwise parameters too.
- The SplatCapture example app, and macOS CI for the package and the example.
- The example views scenes in 3D with [SplatKit](https://github.com/Xget7/splatkit-ios)
  (MIT): a Recent Scenes list, **View in 3D** after a capture, and a preset
  picker. It needs iOS 17, SplatKit's minimum; the SDK still supports iOS 16.
- SplatCapture is a reference app: Liquid Glass on iOS 26 (bordered capsules
  and materials before it) in light and dark, the whole lifecycle (capture,
  upload, progress, thumbnail, view, delete), and a screen for every way a
  run stops. An interrupted run resumes with `resume(_:)`, and after the app
  is killed with `resume(sceneID:…)` from a capture it keeps on disk, without
  paying twice. Building it needs Xcode 26; the SDK still builds with 16.4.
- SplatCapture's viewer has an Info sheet with a scene's details: preset,
  splats, quality metrics, training and processing time, and file sizes.
- SplatCapture asks to keep recording or discard when Stop comes before 30
  seconds, instead of uploading a video the API refuses (422
  `source_unusable`, before any charge). The README says how long to record.
- A "View scenes in 3D" section in the README. It covers downloading SPZ and
  drawing it with SplatKit, including SplatKit's iOS 17 and A14 requirement,
  its orientation, and its SPZ size limit. Splat3D doesn't depend on SplatKit.
- An MIT license, in `LICENSE`.

### Changed

- `SplatClient.init`'s `pollingInterval` and `pollingTimeout` are optional and
  default to the `Configuration` values. Existing calls compile unchanged.
- `SplatError.timeout` and `.cancelled` now document what throws them: the
  client giving up on polling, and a scene cancelled on the server.
- `SplatError.apiError` looks through `.interrupted`.
- A launch the API failed for good (`upstream_error`) is not retried: every
  repeat replays the same stored failure.
- Polls make one request each and wait out failures at the polling interval,
  so per-request retries no longer run past the deadline.
- Request bodies are encoded with sorted keys, so a repeated launch is
  byte-identical.
- `.processingFailed` is no longer documented as final: the pipeline can
  complete a scene the stale-job sweep had failed.
- Scene IDs are percent-encoded as a single path segment.
- List cursors are percent-encoded in full. The API decodes a bare `+` in a
  query string as a space, which would corrupt the timestamp cursor's
  `+00:00` offset.
- A failed scene reports the API's `processing_error` as its failure message.
- `processScene` and `createAndProcess` fit captures to the process route's
  limits: over 1,000 ARKit poses and over 50,000 LiDAR points are thinned
  evenly, and fewer than 5 poses are not sent (the pipeline then solves poses
  itself). Before, a scan longer than about 100 seconds failed with a 400
  after its upload.
- A 429's description is the server's message when it sent one, so a used-up
  quota says so and how to raise it, instead of "Rate limited".
- Interpolating a `SplatError.APIError` prints its message, as 0.1.0's
  `String` payload did; `debugDescription` has every field.
- Thumbnails link to the API the client talks to, not always production.
- `SplatScene.thumbnailURL` is documented as needing your API key for a
  private scene, so load a thumbnail with `getSceneThumbnail(id:)` rather than
  from the URL. The example's Recent Scenes list does, in place of `AsyncImage`.
- An error response that isn't from the API (an edge proxy's HTML page, or an
  empty or very long body) reads as its HTTP reason phrase, such as
  "Bad Gateway", instead of the raw page.
- Splat3D targets API 1.3.0. It reads the launch answers' snake_case keys,
  `scene_id` and `upload_url` from `createScene`, `scene_id` from
  `processScene` and `retrainScene`, and falls back to the `sceneId`,
  `uploadUrl` and `id` keys older APIs send. The API deprecated `sceneId` and
  `uploadUrl` in 1.3.0.
- `retrainScene(id:preset:)` sends the preset by name, `{"preset": "quality"}`,
  instead of the billing tier, `{"quality_tier": "pro"}`. The call is
  unchanged. `/retrain` takes `preset` since API 1.3.0; an older API ignores
  it and retrains at `standard`.
- `SceneStatus`'s `preview*` statuses are documented as legacy: the pipeline
  no longer makes a preview, so only older scenes hold one. `.processing` is
  documented as the status a launch reports, since API 1.1.0 reports a
  scene's pipeline stage instead.
- `SplatScene.processingStage` and `processingPct` are documented as `nil`
  unless the scene is processing, and `Usage`'s GPU and storage fields as
  deprecated by the API.
- `cancelScene(id:)` is documented as refusing only a finished scene. It no
  longer claims the preview stages can't be cancelled.
- `SplatScene.thumbnailURL` is the API's `thumbnail_url` when that is an
  absolute URL. Otherwise, when the scene has `thumbnail_url` or
  `thumbnail_r2_key`, it is `/v1/scenes/{id}/thumbnail` on the client's base
  URL. It used to follow `thumbnail_r2_key` alone, a storage key. Encoding a
  scene writes `thumbnail_url`.
- `deleteScene(id:)` is documented as API 1.3.0's soft delete: it cancels an
  unfinished scene under the cancel refund rules, and a 409 or 503 means try
  again. The SDK never retries it.
- `waitForScene(id:onProgress:)` is documented as tolerating a short run of
  401 or 404 for older APIs; the API now answers a database failure with 503.
- `SplatScene.viewerURL`'s documentation: list items carry `viewer_url` since
  API 1.1.0, so only older APIs' list items get a built link.

### Deprecated

- `listScenes()`. It returns only the first page (up to 50 scenes) although
  it was documented as returning every scene. Use `listScenePage(cursor:limit:)`
  or `allScenes(pageSize:)`.

### Fixed

- `uploadVideo` and `createAndProcess` sent a missing or empty file as an
  empty upload, which storage accepted, so the launch was charged for an
  empty video. They now throw `.uploadFailed` with a `URLError`
  (`.fileDoesNotExist`, `.noPermissionsToReadFile`, `.fileIsDirectory` or
  `.zeroByteResource`) before sending anything, and `createAndProcess` before
  it creates the scene.
- Viewer URLs pointed at the retired `splat-3d.com/s/{id}` route, which returns
  404; they now use `/tour/{id}`.
- A complete scene whose response has `viewer_url: null`, because it has no
  model to show, got a made-up `/tour/{id}` link. Now `viewerURL` is `nil`;
  the link is built only for responses without the field, such as list items
  from APIs before 1.1.0.
- `preview_ready` decodes as an in-progress status instead of failing.
- `SplatScene.isProcessing` is true for every non-terminal status. It was
  false for `estimating_poses` and the `preview_*` stages the pipeline writes.
- `SplatScene.downloadURL`'s documentation: the URL needs the API key, and
  serves the API's default format unless `?format=` names one.
- `getUsage()` decodes an answer without `gpu_seconds_used`, `storage_bytes`,
  `limits.gpu_seconds` or `limits.storage_bytes`, which API 1.2.0 deprecated:
  a missing one reads 0. It used to throw.

## 0.1.0

Initial release.
