import Foundation

/// Whether the phone moves too fast for sharp frames.
///
/// Each frame gives a turn rate and a speed against the frame before it,
/// and the median of the last few decides, so one jittery pose can't:
///
///   frames  ●───●───●───●───●───●
///   rates     r1  r2  r3  r4  r5  ──> median ──> turn blur = turn rate × exposure × fx
///                                                move blur = speed × exposure × fx
///                                                            / assumedDistance
///
///   "Moving fast" starts  when either blur > maxBlur, or ARKit reports
///                         excessive motion;
///                 ends    once both blurs stay under calmShare of maxBlur,
///                         and ARKit is fine, for calmDuration.
public struct PaceCheck: Sendable {

    // MARK: Limits
    //
    // Starting values, not measured. Checked by eye on Zach's iPhone on
    // 2026-12-13, where a fast swing showed "Moving fast". To tune them,
    // read the numbers off the Debug readout on the scan screen.

    /// The most blur allowed, from a turn or a move, in pixels of ARKit's
    /// camera image: about 1% of a 1920 px wide image. With a 1/60 s
    /// exposure and a 1500 px focal length, it is a turn of 0.8 rad/s
    /// (46°/s), or a move of 0.8 m/s at `assumedDistance`. A turn's blur is
    /// exact for a pan or a tilt at the image's middle; it overstates a
    /// roll's.
    static let maxBlur: Float = 20

    /// How far away the subject is taken to be, in meters, to turn a move
    /// into blur: the check doesn't know the depth. Nearer subjects blur
    /// more, farther ones less.
    static let assumedDistance: Float = 1

    /// "Moving fast" ends once both blurs stay under this share of
    /// `maxBlur`...
    static let calmShare: Float = 0.6

    /// ...for this long, so the chip doesn't flicker as a swing slows.
    static let calmDuration: TimeInterval = 0.5

    /// The rates the median is taken over. One jittery pose skews two rates,
    /// into it and out of it, which can't move the median of five. At the
    /// app's 30 polls a second, five rates span about 170 ms.
    static let windowSize = 5

    // MARK: State

    /// Whether the scan screen says "Moving fast".
    public private(set) var isMovingFast = false
    /// The smoothed motion, once there are `windowSize` rates.
    public private(set) var reading: PaceReading?

    private var last: CameraSample?
    private var turnRates: [Float] = []
    private var speeds: [Float] = []
    /// When the motion last became calm, while "Moving fast" is on.
    private var calmSince: TimeInterval?

    public init() {}

    /// Take in the next frame.
    @discardableResult
    public mutating func add(_ sample: CameraSample) -> PaceChange {
        // Polled faster than ARKit's frames, the same frame comes again.
        if let last, sample.time <= last.time {
            return .unchanged
        }

        measure(sample)
        last = sample
        return decide(sample)
    }

    /// Forget the motion so far: ARKit's poses can't be trusted for now.
    public mutating func reset() {
        self = PaceCheck()
    }

    // MARK: Steps

    /// Where the motion stands against the limits.
    private enum Level {
        case calm
        case between
        case fast
    }

    /// The rates from the last frame to `sample`, and the reading from them.
    private mutating func measure(_ sample: CameraSample) {
        guard let last else {
            return
        }

        let interval = Float(sample.time - last.time)
        turnRates.append(Self.angle(from: last.axes, to: sample.axes) / interval)
        speeds.append(length(sample.position - last.position) / interval)
        if turnRates.count > Self.windowSize {
            turnRates.removeFirst()
            speeds.removeFirst()
        }

        guard turnRates.count == Self.windowSize else {
            return
        }
        let turnRate = Self.median(turnRates)
        let speed = Self.median(speeds)
        let blurPerUnit = Float(sample.exposure) * sample.focalLength
        reading = PaceReading(
            turnRate: turnRate,
            speed: speed,
            turnBlur: turnRate * blurPerUnit,
            moveBlur: speed * blurPerUnit / Self.assumedDistance
        )
    }

    /// Turn "Moving fast" on at once, and off only after a calm moment.
    private mutating func decide(_ sample: CameraSample) -> PaceChange {
        let level = level(of: sample)

        if !isMovingFast {
            guard level == .fast else {
                return .unchanged
            }
            isMovingFast = true
            calmSince = nil
            return .started
        }

        guard level == .calm else {
            calmSince = nil
            return .unchanged
        }
        let since = calmSince ?? sample.time
        calmSince = since
        guard sample.time - since >= Self.calmDuration else {
            return .unchanged
        }
        isMovingFast = false
        calmSince = nil
        return .stopped
    }

    private func level(of sample: CameraSample) -> Level {
        if sample.arkit == .excessive {
            return .fast
        }
        // Too few frames yet to call it either way.
        guard let reading else {
            return .between
        }

        let share = max(reading.turnBlur, reading.moveBlur) / Self.maxBlur
        if share > 1 {
            return .fast
        }
        if share < Self.calmShare {
            return .calm
        }
        return .between
    }

    // MARK: Math

    /// The angle between two orientations, in radians, whatever the turn's
    /// axis. With the camera's axes aᵢ before and bᵢ after:
    ///
    ///   cos θ = (Σ aᵢ·bᵢ − 1) / 2      sin θ = |Σ aᵢ × bᵢ| / 2
    static func angle(from before: [SIMD3<Float>], to after: [SIMD3<Float>]) -> Float {
        var dots: Float = 0
        var crosses = SIMD3<Float>.zero
        for (a, b) in zip(before, after) {
            dots += dot(a, b)
            crosses += cross(a, b)
        }
        return atan2(length(crosses) / 2, (dots - 1) / 2)
    }

    private static func median(_ values: [Float]) -> Float {
        let sorted = values.sorted()
        let middle = sorted.count / 2
        if sorted.count % 2 == 1 {
            return sorted[middle]
        }
        return (sorted[middle - 1] + sorted[middle]) / 2
    }
}

/// How a frame changed "Moving fast".
public enum PaceChange: Equatable, Sendable {
    case unchanged
    /// The app plays its haptic.
    case started
    case stopped
}

/// The motion, smoothed.
public struct PaceReading: Equatable, Sendable {
    /// rad/s.
    public let turnRate: Float
    /// m/s.
    public let speed: Float
    /// Pixels the turn smears over one exposure.
    public let turnBlur: Float
    /// Pixels the move smears over one exposure, at `assumedDistance`.
    public let moveBlur: Float
}

// MARK: - Vectors (stdlib SIMD has no dot or cross)

private func dot(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Float {
    (a * b).sum()
}

private func cross(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> SIMD3<Float> {
    SIMD3(a.y * b.z - a.z * b.y, a.z * b.x - a.x * b.z, a.x * b.y - a.y * b.x)
}

private func length(_ v: SIMD3<Float>) -> Float {
    dot(v, v).squareRoot()
}
