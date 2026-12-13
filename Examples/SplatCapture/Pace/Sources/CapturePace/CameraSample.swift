import Foundation

/// One camera frame, as the pace check needs it: ARKit's numbers in plain
/// Swift types, so the check runs, and is tested, without ARKit.
public struct CameraSample: Sendable {

    /// `simd_float4x4.columns`: the camera's x, y and z axes, then its
    /// position, each with a 4th component the check ignores.
    public typealias Columns = (SIMD4<Float>, SIMD4<Float>, SIMD4<Float>, SIMD4<Float>)

    /// `ARFrame.timestamp`.
    let time: TimeInterval
    /// The camera's x, y and z axes, in world space.
    let axes: [SIMD3<Float>]
    /// The camera's position, in meters.
    let position: SIMD3<Float>
    /// `ARCamera.exposureDuration`.
    let exposure: TimeInterval
    /// The focal length in pixels: fx of `ARCamera.intrinsics`.
    let focalLength: Float
    /// What ARKit itself says of the motion.
    let arkit: ARKitMotion

    public init(time: TimeInterval, transform: Columns, exposure: TimeInterval, focalLength: Float, arkit: ARKitMotion) {
        self.time = time
        axes = [transform.0, transform.1, transform.2].map(Self.xyz)
        position = Self.xyz(transform.3)
        self.exposure = exposure
        self.focalLength = focalLength
        self.arkit = arkit
    }

    private static func xyz(_ column: SIMD4<Float>) -> SIMD3<Float> {
        SIMD3(column.x, column.y, column.z)
    }
}

/// ARKit's own verdict on the motion.
public enum ARKitMotion: Sendable {
    /// Tracking normally.
    case fine
    /// `.limited(.excessiveMotion)`.
    case excessive
}
