import Foundation
import simd

struct CaptureGate {
    enum Decision: Equatable {
        case capture
        case tooFast
        case wait
    }

    var minimumDistance: Float = 0.2
    var minimumAngle: Float = 12 * .pi / 180
    var sharpBlur: Float = 4
    var maximumBlur: Float = 12

    private(set) var lastPhoto: simd_float4x4?
    private var previous: (pose: simd_float4x4, time: TimeInterval)?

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
        let progress = max(
            simd_distance(pose.position, lastPhoto.position) / minimumDistance,
            Self.angle(from: lastPhoto, to: pose) / minimumAngle)
        guard progress >= 1 else { return .wait }
        let allowed = simd_mix(sharpBlur, maximumBlur, min(progress - 1, 1))
        return blur <= allowed ? .capture : .wait
    }

    mutating func photoTaken(at pose: simd_float4x4) {
        lastPhoto = pose
    }

    static func angle(from a: simd_float4x4, to b: simd_float4x4) -> Float {
        2 * asin(min(1, simd_distance(simd_normalize(a.forward), simd_normalize(b.forward)) / 2))
    }

    static func blur(
        from a: simd_float4x4, to b: simd_float4x4, elapsed: Float, exposure: Float, focalLength: Float
    ) -> Float {
        let turning = angle(from: a, to: b)
        let moving = simd_distance(a.position, b.position) / 1.5
        return (turning + moving) / elapsed * exposure * focalLength
    }
}
