import Foundation
import XCTest
@testable import CapturePace

// MARK: - PaceCheck tests
//
// A simulated phone, sampled 30 times a second as the app polls ARKit, with
// a 1/60 s exposure and a 1500 px focal length. Its speeds come from the
// check's own limits (e.g. "4 × the turn limit"), so tuning a limit on real
// captures keeps the tests meaning what they say.

final class PaceCheckTests: XCTestCase {

    private let up: SIMD3<Float> = [0, 1, 0]
    private let sideways: SIMD3<Float> = [1, 0, 0]

    // MARK: Not fast

    func testStillIsNotFast() throws {
        var phone = Phone()
        var check = PaceCheck()

        let changes = check.add(phone.hold(for: 2))

        XCTAssertFalse(check.isMovingFast)
        XCTAssertEqual(changes, [])
        let reading = try XCTUnwrap(check.reading)
        XCTAssertEqual(reading.turnRate, 0, accuracy: 0.001)
        XCTAssertEqual(reading.speed, 0, accuracy: 0.001)
    }

    func testSlowPanIsNotFast() throws {
        var phone = Phone()
        var check = PaceCheck()
        let slow = phone.turnRate(blurring: PaceCheck.maxBlur / 4)

        let changes = check.add(phone.move(for: 2, turnRate: slow, about: up))

        XCTAssertFalse(check.isMovingFast)
        XCTAssertEqual(changes, [])
        let reading = try XCTUnwrap(check.reading)
        XCTAssertEqual(reading.turnRate, slow, accuracy: slow / 100)
        XCTAssertEqual(reading.turnBlur, PaceCheck.maxBlur / 4, accuracy: 0.1)
    }

    func testSlowMoveIsNotFast() {
        var phone = Phone()
        var check = PaceCheck()
        let slow = phone.speed(blurring: PaceCheck.maxBlur / 4)

        let changes = check.add(phone.move(for: 2, velocity: sideways * slow))

        XCTAssertFalse(check.isMovingFast)
        XCTAssertEqual(changes, [])
    }

    func testShortExposureTurnIsNotFast() throws {
        // The same turn blurs twice the limit at 1/60 s, and 6% of that at
        // 1/1000 s: the exposure decides, not the turn alone.
        var phone = Phone()
        var check = PaceCheck()
        let turn = phone.turnRate(blurring: PaceCheck.maxBlur * 2)
        phone.exposure = 1.0 / 1000

        check.add(phone.move(for: 2, turnRate: turn, about: up))

        XCTAssertFalse(check.isMovingFast)
        let reading = try XCTUnwrap(check.reading)
        XCTAssertEqual(reading.turnBlur, turn * 0.001 * Phone.focalLength, accuracy: 0.1)
    }

    func testFastWalkInDaylightIsNotFast() throws {
        // A walk that blurs twice the limit at 1/60 s blurs 24% of it at
        // 1/500 s, a daylight exposure: its frames are sharp.
        var phone = Phone()
        var check = PaceCheck()
        let walk = phone.speed(blurring: PaceCheck.maxBlur * 2)
        phone.exposure = 1.0 / 500

        let changes = check.add(phone.move(for: 2, velocity: sideways * walk))

        XCTAssertFalse(check.isMovingFast)
        XCTAssertEqual(changes, [])
        let reading = try XCTUnwrap(check.reading)
        XCTAssertEqual(reading.moveBlur, PaceCheck.maxBlur * 2 * 60 / 500, accuracy: 0.1)
    }

    // MARK: Fast

    func testFastTurnIsFast() throws {
        var phone = Phone()
        var check = PaceCheck()
        let fast = phone.turnRate(blurring: PaceCheck.maxBlur * 4)

        let changes = check.add(phone.move(for: 0.5, turnRate: fast, about: up))

        XCTAssertTrue(check.isMovingFast)
        XCTAssertEqual(changes, [.started])
        let reading = try XCTUnwrap(check.reading)
        XCTAssertEqual(reading.turnRate, fast, accuracy: fast / 100)
    }

    func testTurnAboutAnyAxis() throws {
        // A tilt and a roll at once: the rate is the whole turn's.
        var phone = Phone()
        var check = PaceCheck()
        let axis: SIMD3<Float> = [1, 2, -1]
        let rate = phone.turnRate(blurring: PaceCheck.maxBlur * 0.8)

        check.add(phone.move(for: 1, turnRate: rate, about: axis))

        let reading = try XCTUnwrap(check.reading)
        XCTAssertEqual(reading.turnRate, rate, accuracy: rate / 100)
    }

    func testFastSidewaysMoveIsFast() throws {
        var phone = Phone()
        var check = PaceCheck()
        let fast = phone.speed(blurring: PaceCheck.maxBlur * 2)

        let changes = check.add(phone.move(for: 0.5, velocity: sideways * fast))

        XCTAssertTrue(check.isMovingFast)
        XCTAssertEqual(changes, [.started])
        let reading = try XCTUnwrap(check.reading)
        XCTAssertEqual(reading.speed, fast, accuracy: fast / 100)
        XCTAssertEqual(reading.moveBlur, PaceCheck.maxBlur * 2, accuracy: 0.1)
        XCTAssertEqual(reading.turnRate, 0, accuracy: 0.001)
    }

    // MARK: Smoothing

    func testOneJitteryFrameIsIgnored() {
        // One pose out of place, as if the phone turned and moved at 4 ×
        // the limits for one frame and back.
        var phone = Phone()
        var check = PaceCheck()
        let turn = phone.turnRate(blurring: PaceCheck.maxBlur * 4) * Float(Phone.frameInterval)
        let shift = sideways * phone.speed(blurring: PaceCheck.maxBlur * 4) * Float(Phone.frameInterval)

        var changes = check.add(phone.hold(for: 1))
        changes += check.add([phone.jolt(turn: turn, about: up, shift: shift)])
        changes += check.add(phone.hold(for: 1))

        XCTAssertFalse(check.isMovingFast)
        XCTAssertEqual(changes, [])
    }

    func testRepeatedFrameIsSkipped() throws {
        // Polled faster than ARKit's frames, the same frame comes twice.
        var phone = Phone()
        var check = PaceCheck()
        let slow = phone.turnRate(blurring: PaceCheck.maxBlur / 4)

        let frames = phone.move(for: 1, turnRate: slow, about: up)
        check.add(frames.flatMap { [$0, $0] })

        let reading = try XCTUnwrap(check.reading)
        XCTAssertEqual(reading.turnRate, slow, accuracy: slow / 100)
    }

    // MARK: Hysteresis

    func testStaysFastBetweenTheLimits() {
        // Under the limit that turns it on, over the one that turns it off.
        var phone = Phone()
        var check = PaceCheck()
        let fast = phone.turnRate(blurring: PaceCheck.maxBlur * 4)
        let between = phone.turnRate(blurring: PaceCheck.maxBlur * 0.8)

        var changes = check.add(phone.move(for: 0.5, turnRate: fast, about: up))
        changes += check.add(phone.move(for: 2, turnRate: between, about: up))

        XCTAssertTrue(check.isMovingFast)
        XCTAssertEqual(changes, [.started])
    }

    func testEndsAfterACalmMoment() {
        var phone = Phone()
        var check = PaceCheck()
        let fast = phone.turnRate(blurring: PaceCheck.maxBlur * 4)

        var changes = check.add(phone.move(for: 0.5, turnRate: fast, about: up))
        changes += check.add(phone.hold(for: PaceCheck.calmDuration / 2))
        XCTAssertTrue(check.isMovingFast, "calm for less than calmDuration")

        changes += check.add(phone.hold(for: PaceCheck.calmDuration + 0.5))
        XCTAssertFalse(check.isMovingFast)
        XCTAssertEqual(changes, [.started, .stopped])
    }

    func testStartsOnceWhileFast() {
        // The haptic plays on .started: once, however long the swing.
        var phone = Phone()
        var check = PaceCheck()
        let fast = phone.turnRate(blurring: PaceCheck.maxBlur * 4)
        let faster = phone.turnRate(blurring: PaceCheck.maxBlur * 8)

        var changes: [PaceChange] = []
        for _ in 0..<5 {
            changes += check.add(phone.move(for: 0.3, turnRate: fast, about: up))
            changes += check.add(phone.move(for: 0.3, turnRate: faster, about: up))
        }

        XCTAssertEqual(changes, [.started])
    }

    // MARK: ARKit

    func testExcessiveMotionAloneIsFast() throws {
        // ARKit says so while the poses look still: either one decides.
        var phone = Phone()
        var check = PaceCheck()

        phone.arkit = .excessive
        var changes = check.add(phone.hold(for: 0.3))
        XCTAssertTrue(check.isMovingFast)

        phone.arkit = .fine
        changes += check.add(phone.hold(for: PaceCheck.calmDuration + 0.5))
        XCTAssertFalse(check.isMovingFast)
        XCTAssertEqual(changes, [.started, .stopped])
        let reading = try XCTUnwrap(check.reading)
        XCTAssertEqual(reading.turnRate, 0, accuracy: 0.001)
    }

    func testResetForgets() {
        // Tracking lost: the motion so far no longer counts.
        var phone = Phone()
        var check = PaceCheck()
        let fast = phone.turnRate(blurring: PaceCheck.maxBlur * 4)

        var changes = check.add(phone.move(for: 0.5, turnRate: fast, about: up))
        check.reset()
        XCTAssertFalse(check.isMovingFast)
        XCTAssertNil(check.reading)

        changes += check.add(phone.move(for: 0.5, turnRate: fast, about: up))
        XCTAssertEqual(changes, [.started, .started])
    }
}

// MARK: - Helpers

/// A simulated phone: its pose, moved frame by frame.
private struct Phone {

    static let frameInterval: TimeInterval = 1.0 / 30
    static let focalLength: Float = 1500

    var exposure: TimeInterval = 1.0 / 60
    var arkit = ARKitMotion.fine

    private var time: TimeInterval = 0
    private var axes: [SIMD3<Float>] = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
    private var position: SIMD3<Float> = .zero

    /// The turn rate, in rad/s, whose blur is `blur` pixels at this exposure.
    func turnRate(blurring blur: Float) -> Float {
        blur / (Float(exposure) * Self.focalLength)
    }

    /// The speed, in m/s, whose blur is `blur` pixels at this exposure, at
    /// the check's assumed distance.
    func speed(blurring blur: Float) -> Float {
        blur * PaceCheck.assumedDistance / (Float(exposure) * Self.focalLength)
    }

    /// Frames over `seconds`, kept still.
    mutating func hold(for seconds: TimeInterval) -> [CameraSample] {
        move(for: seconds)
    }

    /// Frames over `seconds`, turning at `turnRate` about `axis` and moving
    /// at `velocity` m/s.
    mutating func move(
        for seconds: TimeInterval,
        turnRate: Float = 0,
        about axis: SIMD3<Float> = [0, 1, 0],
        velocity: SIMD3<Float> = .zero
    ) -> [CameraSample] {
        let step = Float(Self.frameInterval)
        let count = Int((seconds / Self.frameInterval).rounded())

        return (0..<count).map { _ in
            time += Self.frameInterval
            axes = axes.map { rotate($0, by: turnRate * step, about: axis) }
            position += velocity * step
            return sample()
        }
    }

    /// The next frame, out of place by `turn` and `shift`: one jittery
    /// pose. The phone itself stays where it was.
    mutating func jolt(turn: Float, about axis: SIMD3<Float>, shift: SIMD3<Float>) -> CameraSample {
        time += Self.frameInterval

        var odd = self
        odd.axes = axes.map { rotate($0, by: turn, about: axis) }
        odd.position += shift
        return odd.sample()
    }

    private func sample() -> CameraSample {
        let columns = (
            SIMD4(axes[0].x, axes[0].y, axes[0].z, 0),
            SIMD4(axes[1].x, axes[1].y, axes[1].z, 0),
            SIMD4(axes[2].x, axes[2].y, axes[2].z, 0),
            SIMD4(position.x, position.y, position.z, 1)
        )
        return CameraSample(time: time, transform: columns, exposure: exposure, focalLength: Self.focalLength, arkit: arkit)
    }

    /// `v` turned by `angle` about `axis` (Rodrigues' formula).
    private func rotate(_ v: SIMD3<Float>, by angle: Float, about axis: SIMD3<Float>) -> SIMD3<Float> {
        let u = axis / (axis * axis).sum().squareRoot()
        let along = u * (u * v).sum()
        let across = SIMD3(u.y * v.z - u.z * v.y, u.z * v.x - u.x * v.z, u.x * v.y - u.y * v.x)
        return v * cos(angle) + across * sin(angle) + along * (1 - cos(angle))
    }
}

private extension PaceCheck {

    /// Add `samples` in order; the changes they made, `.unchanged` left out.
    @discardableResult
    mutating func add(_ samples: [CameraSample]) -> [PaceChange] {
        samples.map { add($0) }.filter { $0 != .unchanged }
    }
}
