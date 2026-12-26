import SwiftUI
import simd

/// The scan from above, turned so that the way the phone faces is always up.
struct ScanMap: View {
    var points: [MapPoint]
    var photos: [MapPhoto]
    var pose: simd_float4x4

    private let pointsPerMetre: CGFloat = 32

    var body: some View {
        Canvas { context, size in
            let middle = CGPoint(x: size.width / 2, y: size.height / 2)
            let (right, forward) = Self.axes(of: pose)
            let place = { (position: SIMD3<Float>) -> CGPoint in
                let offset = position - pose.position
                return CGPoint(
                    x: middle.x + CGFloat(simd_dot(offset, right)) * pointsPerMetre,
                    y: middle.y - CGFloat(simd_dot(offset, forward)) * pointsPerMetre
                )
            }
            let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -16, dy: -16)

            for point in points {
                let spot = place(point.position)
                guard bounds.contains(spot) else { continue }
                let color = Color(
                    red: Double(point.color.x), green: Double(point.color.y), blue: Double(point.color.z))
                context.fill(Path(ellipseIn: CGRect(x: spot.x - 1.2, y: spot.y - 1.2, width: 2.4, height: 2.4)), with: .color(color))
            }
            for photo in photos {
                let spot = place(photo.pose.position)
                guard bounds.contains(spot) else { continue }
                let heading = Self.axes(of: photo.pose).forward
                var turned = context
                turned.translateBy(x: spot.x, y: spot.y)
                turned.rotate(by: .radians(atan2(
                    Double(simd_dot(heading, right)), Double(simd_dot(heading, forward)))))
                let frame = CGRect(x: -6, y: -8, width: 12, height: 16)
                turned.draw(Image(uiImage: photo.preview), in: frame)
                turned.stroke(Path(frame), with: .color(.white), lineWidth: 0.8)
            }
            context.fill(
                Path(ellipseIn: CGRect(x: middle.x - 6, y: middle.y - 6, width: 12, height: 12)),
                with: .color(.white))
        }
        .accessibilityHidden(true)
    }

    /// Level directions to the camera's right and ahead of it.
    static func axes(of pose: simd_float4x4) -> (right: SIMD3<Float>, forward: SIMD3<Float>) {
        var ahead = pose.forward
        // Looking straight down has no heading, so use where the top of the phone points.
        if abs(ahead.y) > 0.95 { ahead = pose.portraitUp }
        ahead.y = 0
        guard simd_length(ahead) > 0.001 else { return ([1, 0, 0], [0, 0, -1]) }
        ahead = simd_normalize(ahead)
        return (simd_cross(ahead, [0, 1, 0]), ahead)
    }
}
