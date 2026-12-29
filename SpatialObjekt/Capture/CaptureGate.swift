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

    static let usualDepth: Float = 2

    var minimumChange: Float = 4 * .pi / 180
    var minimumInterval: TimeInterval = 0.3
    var depth = usualDepth
    var spacing: Float = 1
    var sharpBlur: Float = 4
    var maximumBlur: Float = 12

    var weakShare: Float = 0.25
    var weakDistance: Float = 0.1

    private(set) var blur = Float.infinity
    private(set) var isOutrun = false
    private(set) var lastPhoto: simd_float4x4?
    private var lastPhotoTime: TimeInterval?
    private var recentDetail: [(time: TimeInterval, detail: Float)] = []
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
        if let lastPhotoTime, time - lastPhotoTime < minimumInterval { return .wait }
        let progress = change(from: lastPhoto.position, lastPhoto.forward, to: pose) / (minimumChange * spacing)
        isOutrun = progress > 4
        guard progress >= 1 else { return .wait }
        let allowed = simd_mix(sharpBlur, maximumBlur, min(progress - 1, 1))
        return blur <= allowed ? .capture : .wait
    }

    mutating func isSharp(_ detail: Float, at time: TimeInterval) -> Bool {
        recentDetail.removeAll { time - $0.time > 0.5 }
        recentDetail.append((time, detail))
        return detail >= 0.85 * (recentDetail.map(\.detail).max() ?? 0)
    }

    func choose(
        _ decision: Decision, pose: simd_float4x4, uncovered: Float, photos: [Coverage.Photo]
    ) -> Choice {
        guard decision != .tooFast else { return .skip }
        let similar = photos.filter {
            change(from: $0.position, $0.forward, to: pose) < minimumChange * spacing / 2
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
        lastPhotoTime = previous?.time
    }

    private func change(from position: SIMD3<Float>, _ forward: SIMD3<Float>, to pose: simd_float4x4) -> Float {
        max(simd_distance(position, pose.position) / depth, Self.angle(between: forward, and: pose.forward))
    }

    static func isOnlyTurning(_ photos: [Coverage.Photo]) -> Bool {
        let recent = photos.suffix(12)
        guard recent.count == 12, let first = recent.first else { return false }
        return recent.allSatisfy { simd_distance($0.position, first.position) < 0.35 }
            && recent.contains { angle(between: $0.forward, and: first.forward) > 0.6 }
    }

    static func spacing(photos: Int, limit: Int) -> Float {
        let used = Float(photos) / Float(limit)
        return 1 + max(0, used - 0.3) * 2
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
