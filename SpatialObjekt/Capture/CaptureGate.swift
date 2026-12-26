import Foundation
import simd

/// Decides when the auto shutter takes a photo: far enough from the last one, and not blurred.
struct CaptureGate {
    enum Decision: Equatable {
        case capture
        case tooFast
        case wait
    }

    /// Neighbouring photos need roughly 80% overlap for the PC tool to match them.
    var minimumDistance: Float = 0.2
    var minimumAngle: Float = 12 * .pi / 180
    var maximumBlur: Float = 4

    private(set) var lastPhoto: simd_float4x4?
    private var previous: (pose: simd_float4x4, time: TimeInterval)?

    /// Call for every camera frame, so that speed is always measured between neighbouring frames.
    mutating func update(
        pose: simd_float4x4, time: TimeInterval, exposure: TimeInterval, focalLength: Float
    ) -> Decision {
        defer { previous = (pose, time) }
        guard let previous, time > previous.time else { return .wait }

        let blur = Self.blur(
            from: previous.pose, to: pose, elapsed: Float(time - previous.time),
            exposure: Float(exposure), focalLength: focalLength
        )
        if blur > maximumBlur { return .tooFast }
        guard let lastPhoto else { return .capture }
        let moved = simd_distance(pose.position, lastPhoto.position) >= minimumDistance
        let turned = Self.angle(from: lastPhoto, to: pose) >= minimumAngle
        return moved || turned ? .capture : .wait
    }

    mutating func photoTaken(at pose: simd_float4x4) {
        lastPhoto = pose
    }

    static func angle(from a: simd_float4x4, to b: simd_float4x4) -> Float {
        acos(min(1, max(-1, simd_dot(simd_normalize(a.forward), simd_normalize(b.forward)))))
    }

    /// Pixels that something 1.5 m away smears across while the shutter is open.
    static func blur(
        from a: simd_float4x4, to b: simd_float4x4, elapsed: Float, exposure: Float, focalLength: Float
    ) -> Float {
        let turning = angle(from: a, to: b)
        let moving = simd_distance(a.position, b.position) / 1.5
        return (turning + moving) / elapsed * exposure * focalLength
    }
}
