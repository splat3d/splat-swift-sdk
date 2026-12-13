# OSCCamera

Lists and downloads clips from an Insta360 X6 over the camera's own Wi-Fi,
so SplatCapture can import a clip without a card reader. It speaks OSC, the
HTTP API the X6 serves at `192.168.42.1`, and ships nothing of Insta360's.
Only SplatCapture uses it: it is not part of the `Splat3D` package.

```swift
let camera = OSCCamera()                      // the phone is on the X6's Wi-Fi
let info = try await camera.connect()         // refuses any model but the X6
let clips = try await camera.clips()          // .insv only, newest first
let clip = clips.first { $0.status == .importable }!
let bytes = try await camera.size(of: clip)
try await camera.download(clip, to: file) { progress in
    print(progress.fractionCompleted)
}
```

What the X6 does, measured on 2026-12-12 with firmware v1.3.59:

- One `.insv` per clip, both lenses in it as two 3840×3840 HEVC tracks.
  The `.lrv` beside it is a proxy, and isn't listed.
- `camera.listFiles` answers 15 entries a page, and says `size: 0` for every
  file. The size comes from the file's `Content-Range`.
- Downloads resume: the camera answers `Range` with 206. It ran about
  7 to 15 MB/s.
- It can fall asleep mid-download and stay silent until touched. The
  download then throws `OSCCameraError.unreachable` and keeps its bytes;
  calling `download` again goes on from there.

## Tests

On a Mac: `swift test` in this folder. On Linux, in Docker:

```bash
docker run --rm -v "$PWD":/pkg -w /pkg swift:5.10 \
  swift test -Xswiftc -strict-concurrency=complete
```

The tests answer with the X6's own recorded answers, in
`Tests/OSCCameraTests/Fixtures`, its serial number blanked.
