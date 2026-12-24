import Foundation

// MARK: - API Fixtures
//
// Response bodies the contract tests replay. Each cites where its keys come
// from: a schema or example in the pinned spec (Fixtures/openapi.json, a copy
// of https://api.splat-3d.com/openapi.json, API 1.3.0) or the API source in
// the gaussian-splatting repo (api/src/..., supabase/migrations/...). Values
// are examples. ContractTests checks every fixture against its spec schema;
// where the source and the spec disagree, the fixture follows the source and
// ContractTests lists the difference. Fixtures named `legacy…` are answers of
// APIs before 1.3.0 (or 1.1.0) that the SDK still reads.

enum Fixture {

    /// A scene ID in the API's format (6 random bytes, hex; createScene in
    /// api/src/lib/scenes.ts). Spec example for Scene.id.
    static let sceneID = "a1b2c3d4e5f6"

    /// `/v1/scenes/{id}` for ``sceneID``.
    static let scenePath = "/v1/scenes/\(sceneID)"

    /// Spec example for ErrorResponse.meta.request_id.
    static let requestID = "550e8400-e29b-41d4-a716-446655440000"

    /// Timestamps as the API writes them since 1.1.0: UTC with milliseconds
    /// (isoTimestamp in api/src/lib/scenes.ts, for every `created_at` and
    /// `updated_at`). The database stores microseconds and an offset.
    static let createdAt = "2026-09-28T12:00:00.123Z"
    static let updatedAt = "2026-09-28T12:14:03.500Z"

    /// Timestamps as APIs before 1.1.0 wrote them: PostgREST's stored value,
    /// up to six fractional digits and a `+00:00` offset.
    static let legacyCreatedAt = "2026-09-28T12:00:00.123456+00:00"
    static let legacyUpdatedAt = "2026-09-28T12:14:03.5+00:00"

    /// The list cursor: the last row's stored `created_at`,
    /// `2026-09-27T09:30:00.654321+00:00`, as unpadded base64url
    /// (encodeCursor in api/src/lib/scenes.ts). Opaque to clients.
    static let pageOneCursor = "MjAyNi0wOS0yN1QwOTozMDowMC42NTQzMjErMDA6MDA"

    /// A cursor as APIs before 1.1.0 sent it, the raw timestamp, which
    /// decodeCursor in api/src/lib/scenes.ts still accepts. It carries a `+`.
    static let legacyCursor = "2026-09-27T09:30:00.654321+00:00"

    // MARK: - Scenes

    /// POST /v1/scenes → 201: createScene's camelCase keys, then the
    /// snake_case ones the create route adds (api/src/routes/scenes.ts).
    /// Spec: CreateSceneResponse, with its examples.
    static let createScene = """
    {
        "data": {
            "sceneId": "a1b2c3d4e5f6",
            "uploadUrl": "https://r2.dev/upload?...",
            "scene_id": "a1b2c3d4e5f6",
            "id": "a1b2c3d4e5f6",
            "upload_url": "https://r2.dev/upload?..."
        },
        "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
    }
    """

    /// POST /v1/scenes → 201 from APIs before 1.3.0: the camelCase keys alone.
    static let legacyCreateScene = """
    {
        "data": { "sceneId": "a1b2c3d4e5f6", "uploadUrl": "https://r2.dev/upload?..." },
        "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
    }
    """

    /// GET /v1/scenes/{id} → 200 for a complete scene: toPublicScene in
    /// api/src/lib/scenes.ts, every key present. A complete scene with a SOG
    /// model gets viewer_url, download_url and format; stage and pct are null
    /// once a scene stops running. Spec: SceneDetailResponse.
    static let completeScene = """
    {
        "data": {
            "id": "a1b2c3d4e5f6",
            "title": "My living room",
            "description": null,
            "address": "123 Main St",
            "status": "complete",
            "training_model": "gsplat",
            "is_public": false,
            "thumbnail_r2_key": "tours/a1b2c3d4e5f6/thumbnail.png",
            "thumbnail_url": "https://api.splat-3d.com/v1/scenes/a1b2c3d4e5f6/thumbnail",
            "num_gaussians": 1940000,
            "ssim": 0.82,
            "psnr_holdout": 24.28,
            "ssim_holdout": 0.79,
            "processing_stage": null,
            "processing_pct": null,
            "processing_error": null,
            "viewer_url": "https://splat-3d.com/tour/a1b2c3d4e5f6",
            "download_url": "https://api.splat-3d.com/v1/scenes/a1b2c3d4e5f6/download",
            "format": "sog",
            "lod_meta_url": null,
            "created_at": "\(createdAt)",
            "updated_at": "\(updatedAt)"
        },
        "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
    }
    """

    /// GET /v1/scenes/{id} → 200 while training: the stored status, the
    /// pipeline stage (pipeline/progress.py STAGE_ORDER), with live stage and
    /// percent from getSceneStatus's Modal probe (api/src/lib/scenes.ts).
    static let trainingScene = """
    {
        "data": {
            "id": "a1b2c3d4e5f6",
            "title": "My living room",
            "description": null,
            "address": null,
            "status": "training",
            "training_model": "gsplat",
            "is_public": false,
            "thumbnail_r2_key": null,
            "thumbnail_url": null,
            "num_gaussians": null,
            "ssim": null,
            "psnr_holdout": null,
            "ssim_holdout": null,
            "processing_stage": "training",
            "processing_pct": 45,
            "eta_seconds": 312,
            "processing_error": null,
            "viewer_url": null,
            "download_url": null,
            "format": null,
            "lod_meta_url": null,
            "created_at": "\(createdAt)",
            "updated_at": "\(updatedAt)"
        },
        "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
    }
    """

    /// GET /v1/scenes/{id} → 200 for a scene whose source never finished
    /// uploading, so nothing was launched: getSceneStatus returns the base
    /// record for `uploading` (api/src/lib/scenes.ts), and only the launch
    /// transaction moves a scene on (claim_scene_launch in
    /// supabase/migrations/20260928120000_atomic_scene_launches.sql).
    static let uploadingScene = """
    {
        "data": {
            "id": "a1b2c3d4e5f6",
            "title": "My living room",
            "description": null,
            "address": null,
            "status": "uploading",
            "training_model": "gsplat",
            "is_public": false,
            "thumbnail_r2_key": null,
            "thumbnail_url": null,
            "num_gaussians": null,
            "ssim": null,
            "psnr_holdout": null,
            "ssim_holdout": null,
            "processing_stage": null,
            "processing_pct": null,
            "processing_error": null,
            "viewer_url": null,
            "download_url": null,
            "format": null,
            "lod_meta_url": null,
            "created_at": "\(createdAt)",
            "updated_at": "\(createdAt)"
        },
        "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
    }
    """

    /// GET /v1/scenes/{id} → 200 while camera poses are solved: the stage
    /// before training in pipeline/progress.py STAGE_ORDER.
    static let estimatingPosesScene = trainingScene
        .replacingOccurrences(of: "\"status\": \"training\"", with: "\"status\": \"estimating_poses\"")
        .replacingOccurrences(of: "\"processing_stage\": \"training\"", with: "\"processing_stage\": \"estimating_poses\"")

    /// GET /v1/scenes/{id} → 200 after the stale-job sweep failed the scene:
    /// processing_error is FAILED_TIMEOUT_MSG from the sweep in
    /// web/src/app/api/internal/scenes/sweep-stale/route.ts.
    static let sweptScene = """
    {
        "data": {
            "id": "a1b2c3d4e5f6",
            "title": "My living room",
            "description": null,
            "address": null,
            "status": "failed",
            "training_model": "gsplat",
            "is_public": false,
            "thumbnail_r2_key": null,
            "thumbnail_url": null,
            "num_gaussians": null,
            "ssim": null,
            "psnr_holdout": null,
            "ssim_holdout": null,
            "processing_stage": null,
            "processing_pct": null,
            "processing_error": "Processing timed out — the GPU job did not complete.",
            "viewer_url": null,
            "download_url": null,
            "format": null,
            "lod_meta_url": null,
            "created_at": "\(createdAt)",
            "updated_at": "\(updatedAt)"
        },
        "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
    }
    """

    /// GET /v1/scenes/{id} → 200 after fail_scene_launch: status failed and
    /// processing_error set to the stored launch error's message.
    static let failedLaunchScene = sweptScene.replacingOccurrences(
        of: "Processing timed out — the GPU job did not complete.",
        with: "Modal rejected the launch (401)."
    )

    /// GET /v1/scenes/{id} → 200 after a cancel, which accepts an uploading
    /// scene and sets status cancelled and processing_error "Cancelled by
    /// user" (cancel_scene in
    /// supabase/migrations/20260929000200_cancel_refund_window.sql).
    static let cancelledScene = uploadingScene
        .replacingOccurrences(of: "\"status\": \"uploading\"", with: "\"status\": \"cancelled\"")
        .replacingOccurrences(of: "\"processing_error\": null", with: "\"processing_error\": \"Cancelled by user\"")

    // MARK: - Scene details (API 1.5.0)
    //
    // gaussian-splatting PR #450 (S3D-534) adds preset, psnr,
    // training_time_seconds, the processing stamps and each model file's
    // size to every scene answer (toPublicScene in api/src/lib/scenes.ts).
    // The pinned spec predates it, so ContractTests lists these keys as
    // undeclared until the spec is refreshed.

    /// GET /v1/scenes/{id} → 200 for a complete scene from API 1.5.0: every
    /// detail set. The values are the examples of PR #450's sceneSchema
    /// (api/src/routes/schemas.ts), the stamps moved to this scene's day.
    /// `format` is `spz` because the scene has one (API 1.4.0, defaultFormat).
    static let completeSceneWithDetails = """
    {
        "data": {
            "id": "a1b2c3d4e5f6",
            "title": "My living room",
            "description": null,
            "address": "123 Main St",
            "status": "complete",
            "training_model": "gsplat",
            "preset": "standard",
            "is_public": false,
            "thumbnail_r2_key": "tours/a1b2c3d4e5f6/thumbnail.png",
            "thumbnail_url": "https://api.splat-3d.com/v1/scenes/a1b2c3d4e5f6/thumbnail",
            "num_gaussians": 1940000,
            "ssim": 0.82,
            "psnr": 26.1,
            "psnr_holdout": 24.28,
            "ssim_holdout": 0.79,
            "training_time_seconds": 233.7,
            "spz_size_bytes": 21000000,
            "sog_size_bytes": 48000000,
            "ply_size_bytes": 460000000,
            "processing_stage": null,
            "processing_pct": null,
            "processing_started_at": "\(processingStartedAt)",
            "processing_completed_at": "\(processingCompletedAt)",
            "processing_error": null,
            "viewer_url": "https://splat-3d.com/tour/a1b2c3d4e5f6",
            "download_url": "https://api.splat-3d.com/v1/scenes/a1b2c3d4e5f6/download",
            "format": "spz",
            "lod_meta_url": null,
            "created_at": "\(createdAt)",
            "updated_at": "\(updatedAt)"
        },
        "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
    }
    """

    /// ``completeSceneWithDetails``'s stamps: launched, then recorded complete.
    static let processingStartedAt = "2026-09-28T12:01:00.000Z"
    static let processingCompletedAt = "2026-09-28T12:10:46.000Z"

    /// GET /v1/scenes/{id} → 200 from API 1.5.0 for a complete scene that
    /// stored none of the details, with no preset in its params: every
    /// detail key present and null (PR #450's "complete legacy row" case).
    static let completeSceneWithNullDetails = completeSceneWithDetails
        .replacingOccurrences(of: "\"preset\": \"standard\"", with: "\"preset\": null")
        .replacingOccurrences(of: "\"psnr\": 26.1", with: "\"psnr\": null")
        .replacingOccurrences(of: "\"training_time_seconds\": 233.7", with: "\"training_time_seconds\": null")
        .replacingOccurrences(of: "\"spz_size_bytes\": 21000000", with: "\"spz_size_bytes\": null")
        .replacingOccurrences(of: "\"sog_size_bytes\": 48000000", with: "\"sog_size_bytes\": null")
        .replacingOccurrences(of: "\"ply_size_bytes\": 460000000", with: "\"ply_size_bytes\": null")
        .replacingOccurrences(of: "\"processing_started_at\": \"\(processingStartedAt)\"", with: "\"processing_started_at\": null")
        .replacingOccurrences(of: "\"processing_completed_at\": \"\(processingCompletedAt)\"", with: "\"processing_completed_at\": null")

    /// ``completeSceneWithDetails`` naming `preset`, e.g. a preset the API
    /// adds after this SDK.
    static func completeScene(preset: String) -> String {
        completeSceneWithDetails.replacingOccurrences(of: "\"preset\": \"standard\"", with: "\"preset\": \"\(preset)\"")
    }

    // MARK: - Visibility (API 1.15.0)
    //
    // gaussian-splatting S3D-631 adds `visibility` (private, link or public)
    // to every scene answer, beside `is_public`, which reads true for link
    // and public (toPublicScene in api/src/lib/scenes.ts, sceneSchema in
    // api/src/routes/schemas.ts). The pinned spec predates it, so
    // ContractTests lists the key as undeclared until the spec is refreshed.
    // Scene fixtures without the key are answers of servers before it.

    /// GET /v1/scenes/{id} → 200 from API 1.15.0 for a complete scene anyone
    /// with the link can open. PATCH answers the same shape.
    static let linkScene = completeScene(visibility: "link", isPublic: true)

    /// ``completeSceneWithDetails`` with `is_public` and `visibility` as
    /// given, e.g. a visibility the API adds after this SDK.
    static func completeScene(visibility: String, isPublic: Bool) -> String {
        completeSceneWithDetails.replacingOccurrences(
            of: "\"is_public\": false,",
            with: "\"is_public\": \(isPublic),\n        \"visibility\": \"\(visibility)\","
        )
    }

    // MARK: - Quality metrics
    //
    // ssim, psnr_holdout and ssim_holdout: GET has sent them since S3D-174,
    // list items since API 1.3.0 (toPublicScene in api/src/lib/scenes.ts).
    // ``completeScene`` carries all three.

    /// GET /v1/scenes/{id} → 200 for a complete `fast` scene: its
    /// output.holdout_ratio defaults to 0 (packages/core/src/params.ts), so
    /// no photos were held out and both holdout metrics are null. ssim is
    /// null too: the complete writeback doesn't store it
    /// (buildCompleteSceneUpdate in web/src/lib/scene-complete.ts).
    static let completeFastScene = completeScene(preset: "fast")
        .replacingOccurrences(of: "\"ssim\": 0.82", with: "\"ssim\": null")
        .replacingOccurrences(of: "\"psnr_holdout\": 24.28", with: "\"psnr_holdout\": null")
        .replacingOccurrences(of: "\"ssim_holdout\": 0.79", with: "\"ssim_holdout\": null")

    /// ``completeScene`` without the three metric keys. No API answers GET
    /// so, but list items from APIs before 1.3.0 did (listScenes selected
    /// no metric columns), and a scene decodes the same either way.
    static let completeSceneWithoutMetrics = completeScene
        .replacingOccurrences(of: "\"ssim\": 0.82,", with: "")
        .replacingOccurrences(of: "\"psnr_holdout\": 24.28,", with: "")
        .replacingOccurrences(of: "\"ssim_holdout\": 0.79,", with: "")

    /// GET /v1/scenes?limit=2 → 200, first of two pages. Items have the shape
    /// GET answers (toPublicScene); meta: the list route in
    /// api/src/routes/scenes.ts and listScenes in api/src/lib/scenes.ts, whose
    /// next_cursor encodes the last row's stored created_at. Spec:
    /// SceneListResponse.
    static let scenePageOne = """
    {
        "data": [
            {
                "id": "a1b2c3d4e5f6",
                "title": "My living room",
                "description": null,
                "address": null,
                "status": "complete",
                "training_model": "gsplat",
                "is_public": false,
                "thumbnail_r2_key": "tours/a1b2c3d4e5f6/thumbnail.png",
                "thumbnail_url": "https://api.splat-3d.com/v1/scenes/a1b2c3d4e5f6/thumbnail",
                "num_gaussians": 1940000,
                "ssim": 0.82,
                "psnr_holdout": null,
                "ssim_holdout": null,
                "processing_stage": null,
                "processing_pct": null,
                "processing_error": null,
                "viewer_url": "https://splat-3d.com/tour/a1b2c3d4e5f6",
                "download_url": "https://api.splat-3d.com/v1/scenes/a1b2c3d4e5f6/download",
                "format": "sog",
                "lod_meta_url": null,
                "created_at": "\(createdAt)",
                "updated_at": "\(updatedAt)"
            },
            {
                "id": "0f1e2d3c4b5a",
                "title": "Kitchen",
                "description": null,
                "address": null,
                "status": "training",
                "training_model": "gsplat",
                "is_public": false,
                "thumbnail_r2_key": null,
                "thumbnail_url": null,
                "num_gaussians": null,
                "ssim": null,
                "psnr_holdout": null,
                "ssim_holdout": null,
                "processing_stage": "training",
                "processing_pct": 45,
                "processing_error": null,
                "viewer_url": null,
                "download_url": null,
                "format": null,
                "lod_meta_url": null,
                "created_at": "2026-09-27T09:30:00.654Z",
                "updated_at": "2026-09-27T09:41:10.200Z"
            }
        ],
        "meta": {
            "request_id": "550e8400-e29b-41d4-a716-446655440000",
            "next_cursor": "\(pageOneCursor)",
            "has_more": true,
            "count": 2
        }
    }
    """

    /// GET /v1/scenes?cursor=…&limit=2 → 200, the last page. Same sources as
    /// ``scenePageOne``.
    static let scenePageTwo = """
    {
        "data": [
            {
                "id": "9a8b7c6d5e4f",
                "title": null,
                "description": null,
                "address": null,
                "status": "failed",
                "training_model": "gsplat",
                "is_public": false,
                "thumbnail_r2_key": null,
                "thumbnail_url": null,
                "num_gaussians": null,
                "ssim": null,
                "psnr_holdout": null,
                "ssim_holdout": null,
                "processing_stage": null,
                "processing_pct": null,
                "processing_error": null,
                "viewer_url": null,
                "download_url": null,
                "format": null,
                "lod_meta_url": null,
                "created_at": "2026-09-20T08:00:00.000Z",
                "updated_at": "2026-09-20T08:31:00.000Z"
            }
        ],
        "meta": {
            "request_id": "550e8400-e29b-41d4-a716-446655440000",
            "next_cursor": null,
            "has_more": false,
            "count": 1
        }
    }
    """

    /// PATCH /v1/scenes/{id} → 200. updateScene answers with toPublicScene,
    /// the public shape GET serves (api/src/lib/scenes.ts). Spec:
    /// SceneDetailResponse.
    static let updatedScene = """
    {
        "data": {
            "id": "a1b2c3d4e5f6",
            "title": "Kitchen",
            "description": null,
            "address": null,
            "status": "complete",
            "training_model": "gsplat",
            "is_public": true,
            "thumbnail_r2_key": "tours/a1b2c3d4e5f6/thumbnail.png",
            "thumbnail_url": "https://api.splat-3d.com/v1/scenes/a1b2c3d4e5f6/thumbnail",
            "num_gaussians": 1940000,
            "ssim": null,
            "psnr_holdout": null,
            "ssim_holdout": null,
            "processing_stage": null,
            "processing_pct": null,
            "processing_error": null,
            "viewer_url": "https://splat-3d.com/tour/a1b2c3d4e5f6",
            "download_url": "https://api.splat-3d.com/v1/scenes/a1b2c3d4e5f6/download",
            "format": "sog",
            "lod_meta_url": null,
            "created_at": "\(createdAt)",
            "updated_at": "2026-09-28T12:20:00.500Z"
        },
        "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
    }
    """

    /// POST /v1/scenes/{id}/process → 200. The saved launch response built by
    /// claim_scene_launch (supabase/migrations/20261010200000_launch_running_cap.sql),
    /// then the snake_case keys the process route adds, to replays too
    /// (api/src/routes/scenes.ts). Spec: ProcessSceneResponse.
    static let processAccepted = """
    {
        "data": {
            "status": "processing",
            "sceneId": "a1b2c3d4e5f6",
            "message": "Processing started. This typically takes 7-15 minutes.",
            "scene_id": "a1b2c3d4e5f6",
            "id": "a1b2c3d4e5f6"
        },
        "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
    }
    """

    /// POST /v1/scenes/{id}/process → 200 from APIs before 1.3.0: the saved
    /// launch response alone.
    static let legacyProcessAccepted = """
    {
        "data": {
            "status": "processing",
            "sceneId": "a1b2c3d4e5f6",
            "message": "Processing started. This typically takes 7-15 minutes."
        },
        "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
    }
    """

    /// POST /v1/scenes/{id}/retrain → 200. `id` and `scene_id` are the NEW
    /// scene, `source_scene_id` the one retrained (retrainScene in
    /// api/src/lib/scenes.ts, and the retrain route in api/src/routes/scenes.ts).
    /// Spec: RetrainSceneResponse.
    static let retrainAccepted = """
    {
        "data": {
            "id": "0f1e2d3c4b5a",
            "source_scene_id": "a1b2c3d4e5f6",
            "retraining": true,
            "quality_tier": "pro",
            "scene_id": "0f1e2d3c4b5a"
        },
        "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
    }
    """

    /// POST /v1/scenes/{id}/retrain → 200 from APIs before 1.3.0: `id` alone
    /// names the new scene.
    static let legacyRetrainAccepted = """
    {
        "data": { "id": "0f1e2d3c4b5a", "retraining": true, "quality_tier": "pro" },
        "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
    }
    """

    /// POST /v1/scenes/{id}/cancel → 200 (cancel route in
    /// api/src/routes/scenes.ts, which adds cancelScene's refund). Spec:
    /// CancelSceneResponse, with its refunded_credits example.
    static let cancelAccepted = """
    {
        "data": { "id": "a1b2c3d4e5f6", "cancelled": true, "refunded": true, "refunded_credits": 20 },
        "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
    }
    """

    // MARK: - Usage

    /// GET /v1/usage → 200. Spec: UsageResponse, with UsageData's examples
    /// (gpu_seconds_used and storage_bytes are deprecated and read 0).
    static let usage = """
    {
        "data": {
            "period": "2026-04",
            "scenes_created": 3,
            "scenes_processed": 2,
            "gpu_seconds_used": 0,
            "storage_bytes": 0,
            "limits": {
                "scenes_created": 100,
                "scenes_processed": 100,
                "gpu_seconds": 36000,
                "storage_bytes": 53687091200
            }
        },
        "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
    }
    """

    /// GET /v1/usage → 200 on the Build plan: `null` scene limits mean
    /// unlimited (PLAN_LIMITS.build in api/src/middleware/quota.ts).
    static let unlimitedUsage = """
    {
        "data": {
            "period": "2026-09",
            "scenes_created": 250,
            "scenes_processed": 240,
            "gpu_seconds_used": 0,
            "storage_bytes": 0,
            "limits": {
                "scenes_created": null,
                "scenes_processed": null,
                "gpu_seconds": 720000,
                "storage_bytes": 1099511627776
            }
        },
        "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
    }
    """

    /// GET /v1/usage → 200 without the four fields UsageData marks
    /// `deprecated: true` (gpu_seconds_used, storage_bytes, limits.gpu_seconds,
    /// limits.storage_bytes): the answer once an API removes them.
    static let usageWithoutDeprecatedFields = """
    {
        "data": {
            "period": "2026-10",
            "scenes_created": 3,
            "scenes_processed": 2,
            "limits": { "scenes_created": 100, "scenes_processed": 100 }
        },
        "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
    }
    """

    // MARK: - Errors

    /// The v1 error envelope (errorHandler in api/src/middleware/error-handler.ts;
    /// spec: ErrorResponse).
    static func error(_ code: String, _ message: String) -> String {
        """
        {
            "error": { "code": "\(code)", "message": "\(message)" },
            "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
        }
        """
    }

    /// 401 from requireApiKeyAuth (api/src/middleware/auth.ts); matches a live
    /// response from api.splat-3d.com on 2026-09-28.
    static let unauthorized = error("unauthorized", "Authentication required. Provide a Bearer s3d_... API key.")

    /// 404 from getSceneStatus (api/src/lib/scenes.ts); also the spec's
    /// ErrorResponse example.
    static let sceneNotFound = error("not_found", "Scene not found.")

    /// 404 from deleteScene for a scene another account owns: the same body
    /// as an unknown ID (api/src/lib/scenes.ts). It was a 403 before 1.3.0.
    static let deleteNotFound = sceneNotFound

    /// 400 from updateScene when nothing is set (api/src/lib/scenes.ts).
    static let nothingToUpdate = error("invalid_input", "No valid fields to update.")

    /// 409 from processScene when a launch exists with another key or body
    /// (api/src/lib/scenes.ts).
    static let launchConflict = error(
        "conflict",
        "This scene already has a launch with different request parameters or idempotency key."
    )

    /// 409 from retrainScene (api/src/lib/scenes.ts).
    static let retrainConflict = error("conflict", "Cannot retrain a scene that is still uploading.")

    /// 409 from cancelScene (api/src/lib/scenes.ts).
    static let cancelConflict = error("conflict", "Cannot cancel scene in 'complete' state.")

    /// 503 from processScene when the launch reservation can't be confirmed
    /// (api/src/lib/scenes.ts); the API asks for the same request again.
    /// Its code was internal_error before 1.3.0.
    static let launchUnconfirmed = error(
        "service_unavailable",
        "Unable to confirm the launch reservation. Retry the same request."
    )

    /// 429 from processScene when the monthly processing quota is used up
    /// (the claim's quota_exceeded outcome in api/src/lib/scenes.ts), its
    /// meta naming the period, limit and field.
    static let processQuotaExceeded = """
    {
        "error": { "code": "quota_exceeded", "message": "Monthly scene processing limit reached." },
        "meta": {
            "request_id": "550e8400-e29b-41d4-a716-446655440000",
            "period": "2026-09",
            "limit": 10,
            "field": "scenes_processed"
        }
    }
    """

    /// 502 from a launch the API claimed and then failed for good: Modal
    /// rejected it, so failLaunch refunded it, failed the scene and stored
    /// this error, which every repeat replays (api/src/lib/scenes.ts;
    /// fail_scene_launch in supabase/migrations/20260928120000_atomic_scene_launches.sql).
    static let launchRejected = error("upstream_error", "Modal rejected the launch (401).")

    /// 400 from processScene when the source isn't in storage, as APIs before
    /// gaussian-splatting #323 coded it. It checks (a HEAD on the scene's
    /// source key) before claiming or charging anything (api/src/lib/scenes.ts).
    static let sourceMissing = error("invalid_input", "Source file not found. Please try uploading again.")

    /// The same 400 with its own code, source_missing, from
    /// gaussian-splatting #323 (api/src/lib/scenes.ts), as 1.3.0 sends it.
    static let sourceMissingCoded = error("source_missing", "Source file not found. Please try uploading again.")

    /// 400 from processScene when two poses name the same frame
    /// (api/src/lib/scenes.ts), before anything is claimed.
    static let duplicatePosePaths = error("invalid_input", "Duplicate file_path values in arkit_poses.")

    /// 422 from processScene for an upload that can't make a scene, before
    /// anything is claimed (refuseUnusableSource in api/src/lib/scenes.ts).
    static let sourceUnusable = error("source_unusable", "The uploaded file is empty.")

    /// 413 from processScene for an upload over the 5,363,466,240-byte cap,
    /// before anything is claimed (refuseOversizedSource in
    /// api/src/lib/scenes.ts).
    static let sourceTooLarge = error("payload_too_large", "Uploaded file is 6.0 GB, which exceeds the 5.0 GB upload limit.")

    /// 409 from processScene for a scene that is no longer uploading and has
    /// no launch of its own, e.g. one cancelled while it uploaded, or one the
    /// web app launched (api/src/lib/scenes.ts).
    static let alreadyProcessing = error("conflict", "Scene is already being processed.")

    /// 401 for a key the API doesn't know (requireApiKeyAuth in
    /// api/src/middleware/auth.ts). Before gaussian-splatting #323 a failed
    /// lookup, e.g. a database blip, answered it too; now that is a 503.
    static let keyLookupFailed = error("unauthorized", "Invalid or expired API key.")

    /// 402 from processScene's credit reservation (api/src/lib/scenes.ts).
    static let insufficientCredits = error(
        "insufficient_credits",
        "Insufficient credits. Need 20 credits to process this scene."
    )

    /// 404 from downloadScene (api/src/lib/scenes.ts).
    static let noModel = error("not_found", "No model file available for this scene.")

    /// 404 from downloadScene for `format=spz` when the scene has no SPZ, or
    /// R2 lacks the file (api/src/lib/scenes.ts). It never falls back to SOG
    /// or PLY.
    static let noSPZ = error("not_found", "No SPZ file available for this scene.")

    /// 404 from getSceneThumbnail (api/src/lib/scenes.ts); matches a live
    /// response from api.splat-3d.com on 2026-09-28.
    static let noThumbnail = error("not_found", "Thumbnail not found.")

    /// Unhandled-error 500 from errorHandler (api/src/middleware/error-handler.ts).
    static let internalError = error("internal_error", "An unexpected error occurred.")

    /// 429 from enforceSceneCreateQuota (api/src/middleware/quota.ts): the
    /// envelope's meta also carries period, limit and field.
    static let quotaExceeded = """
    {
        "error": {
            "code": "quota_exceeded",
            "message": "Monthly scene creation limit reached (10 scenes per month). Upgrade your plan for higher limits."
        },
        "meta": {
            "request_id": "550e8400-e29b-41d4-a716-446655440000",
            "period": "2026-09",
            "limit": 10,
            "field": "scenes_created"
        }
    }
    """

    /// 422 from createScene's per-tier envelope check (api/src/lib/scenes.ts);
    /// `details` is the spec's ErrorResponse.error.details example.
    static let tierViolation = """
    {
        "error": {
            "code": "invalid_input",
            "message": "Parameter(s) out of range for the standard tier: iterations=15000 requires the quality tier or higher.",
            "details": [
                {
                    "field": "iterations",
                    "value": 15000,
                    "allowed": { "min": 3000, "max": 10000 },
                    "tier": "standard",
                    "hint": "iterations=15000 requires the quality tier or higher."
                }
            ]
        },
        "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
    }
    """

    /// 400 for a request that fails route schema validation, here `limit=0`
    /// on the list: validationHook (api/src/middleware/validation-hook.ts)
    /// puts one `{field, message}` per zod issue in `details` and joins them
    /// into `message`. Generated with the API's zod 3.25.76.
    static let validationFailure = """
    {
        "error": {
            "code": "invalid_input",
            "message": "limit: Number must be greater than or equal to 1",
            "details": [{ "field": "limit", "message": "Number must be greater than or equal to 1" }]
        },
        "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
    }
    """

    /// The same failure from APIs before 1.1.0, outside the error envelope:
    /// @hono/zod-validator 0.7.6 with no defaultHook returned
    /// `c.json({ success: false, error: ZodError }, 400)`. Generated with the
    /// API's zod 3.25.76 against listScenesQuerySchema for `limit=0`.
    static let legacyValidationFailure = """
    {"success":false,"error":{"issues":[{"code":"too_small","minimum":1,"type":"number","inclusive":true,"exact":false,"message":"Number must be greater than or equal to 1","path":["limit"]}],"name":"ZodError"}}
    """

    /// 400 from downloadScene for `format=glb`, a format the route doesn't
    /// accept (the pinned spec lists sog, ply and spz). The same validation
    /// failure as ``validationFailure``, generated with zod 3.25.76.
    static let unknownFormat = """
    {
        "error": {
            "code": "invalid_input",
            "message": "format: Invalid enum value. Expected 'sog' | 'ply' | 'spz', received 'glb'",
            "details": [{ "field": "format", "message": "Invalid enum value. Expected 'sog' | 'ply' | 'spz', received 'glb'" }]
        },
        "meta": { "request_id": "550e8400-e29b-41d4-a716-446655440000" }
    }
    """
}
