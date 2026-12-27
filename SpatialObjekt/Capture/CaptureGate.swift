import Foundation
import simd

struct CaptureGate {
    enum Decision: Equatable {
        case capture
        case tooFast
        case wait
    }

    enum Choice: Equatable {
        case skip
        case add
        case replace(Int)
    }

    var minimumDistance: Float = 0.2
    var minimumAngle: Float = 12 * .pi / 180
    var sharpBlur: Float = 4
    var maximumBlur: Float = 12

    var weakShare: Float = 0.25
    var weakDistance: Float = 0.1

    private(set) var blur = Float.infinity
    private(set) var lastPhoto: simd_float4x4?
    private var previous: (pose: simd_float4x4, time: TimeInterval)?

    mutating func update(
        pose: simd_float4x4, time: TimeInterval, exposure: TimeInterval, focalLength: Float
    ) -> Decision {
        defer { previous = (pose, time) }
        guard let previous, time > previous.time else { return .wait }

        blur = Self.blur(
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

    func choose(
        _ decision: Decision, pose: simd_float4x4, uncovered: Float, photos: [Coverage.Photo]
    ) -> Choice {
        guard decision != .tooFast else { return .skip }
        let similar = photos.filter {
            simd_distance($0.position, pose.position) < minimumDistance * 0.75
                && Self.angle(between: $0.forward, and: pose.forward) < minimumAngle * 0.75
        }
        if let worst = similar.max(by: { $0.blur < $1.blur }), worst.blur > sharpBlur, blur < worst.blur * 0.6 {
            return .replace(worst.id)
        }
        if decision == .capture, similar.isEmpty { return .add }

        guard uncovered > weakShare, blur <= sharpBlur else { return .skip }
        let others = photos.map(\.position) + (lastPhoto.map { [$0.position] } ?? [])
        return others.allSatisfy { simd_distance($0, pose.position) >= weakDistance } ? .add : .skip
    }

    mutating func photoTaken(at pose: simd_float4x4) {
        lastPhoto = pose
    }

    static func angle(from a: simd_float4x4, to b: simd_float4x4) -> Float {
        angle(between: a.forward, and: b.forward)
    }

    static func angle(between a: SIMD3<Float>, and b: SIMD3<Float>) -> Float {
        2 * asin(min(1, simd_distance(simd_normalize(a), simd_normalize(b)) / 2))
    }

    static func blur(
        from a: simd_float4x4, to b: simd_float4x4, elapsed: Float, exposure: Float, focalLength: Float
    ) -> Float {
        let turning = angle(from: a, to: b)
        let moving = simd_distance(a.position, b.position) / 1.5
        return (turning + moving) / elapsed * exposure * focalLength
    }
}
