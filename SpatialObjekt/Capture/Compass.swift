import CoreMotion
import simd

struct NorthEstimate {
    private static let samplesNeeded: Float = 20
    private static let steadiness: Float = 0.9

    private var sum = SIMD2<Float>.zero
    private var count: Float = 0

    var degrees: Double? {
        guard count >= Self.samplesNeeded, simd_length(sum) / count > Self.steadiness else { return nil }
        return Double(atan2(sum.y, sum.x) * 180 / .pi)
    }

    mutating func add(forward: SIMD3<Float>, north: Float, east: Float) {
        guard simd_length(SIMD2(forward.x, forward.z)) > 0.5, simd_length(SIMD2(north, east)) > 0.5 else { return }
        let turn = atan2(east, north) - atan2(forward.x, -forward.z)
        sum += SIMD2(cos(turn), sin(turn))
        count += 1
    }
}

final class Compass {
    private(set) var estimate = NorthEstimate()
    private let manager = CMMotionManager()

    func start() {
        guard manager.isDeviceMotionAvailable, !manager.isDeviceMotionActive,
              CMMotionManager.availableAttitudeReferenceFrames().contains(.xTrueNorthZVertical) else { return }
        manager.deviceMotionUpdateInterval = 0.05
        manager.startDeviceMotionUpdates(using: .xTrueNorthZVertical)
    }

    func stop() {
        manager.stopDeviceMotionUpdates()
    }

    func compare(with forward: SIMD3<Float>) {
        guard let motion = manager.deviceMotion,
              [.medium, .high].contains(motion.magneticField.accuracy) else { return }
        let turn = motion.attitude.rotationMatrix, down = motion.gravity
        let isToDevice = hypot(turn.m13 + down.x, turn.m23 + down.y) <= hypot(turn.m31 + down.x, turn.m32 + down.y)
        let back = isToDevice ? (turn.m31, turn.m32) : (turn.m13, turn.m23)
        estimate.add(forward: forward, north: Float(-back.0), east: Float(back.1))
    }
}
