import SwiftUI
import simd

/// A small 3D view of the scan: tracked points like stars, with the photos hanging among them.
/// It looks down from above and behind the phone, turned so that the way the phone faces is up.
struct ScanMap: View {
    var points: [MapPoint]
    var photos: [MapPhoto]
    var pose: simd_float4x4

    var body: some View {
        Canvas { context, size in
            let viewer = Viewer(pose: pose, size: size)
            let bounds = CGRect(origin: .zero, size: size).insetBy(dx: -20, dy: -20)

            for (index, point) in points.enumerated() {
                guard let seen = viewer.project(point.position), bounds.contains(seen.spot) else { continue }
                // Uneven sizes keep the points from looking like a grid.
                let radius = min(2.2, seen.scale * (0.018 + 0.006 * CGFloat(index % 4)))
                context.fill(
                    Path(ellipseIn: CGRect(
                        x: seen.spot.x - radius, y: seen.spot.y - radius,
                        width: radius * 2, height: radius * 2)),
                    with: .color(Color(
                        red: Double(point.color.x), green: Double(point.color.y), blue: Double(point.color.z))))
            }

            let visible = photos.compactMap { photo -> (photo: MapPhoto, spot: CGPoint, scale: CGFloat)? in
                guard let seen = viewer.project(photo.pose.position), bounds.contains(seen.spot) else { return nil }
                return (photo, seen.spot, seen.scale)
            }
            // Far ones first, so that nearer photos cover them.
            for item in visible.sorted(by: { $0.scale < $1.scale }) {
                let height = min(34, max(9, item.scale * 0.42))
                let frame = CGRect(x: -height * 0.375, y: -height / 2, width: height * 0.75, height: height)
                var turned = context
                turned.translateBy(x: item.spot.x, y: item.spot.y)
                turned.rotate(by: .radians(viewer.turn(of: item.photo.pose)))
                turned.draw(Image(uiImage: item.photo.preview), in: frame)
                turned.stroke(Path(frame), with: .color(.white), lineWidth: 0.8)
            }

            if let phone = viewer.project(pose.position) {
                let ball = CGRect(x: phone.spot.x - 7, y: phone.spot.y - 7, width: 14, height: 14)
                context.fill(Path(ellipseIn: ball), with: .radialGradient(
                    Gradient(colors: [.white, Color(white: 0.72)]),
                    center: CGPoint(x: ball.midX - 2, y: ball.midY - 3), startRadius: 1, endRadius: 10))
            }
        }
        .accessibilityHidden(true)
    }

    /// The pretend camera that the map is seen through.
    struct Viewer {
        private static let distance: Float = 3.2
        private static let tilt: Float = 62 * .pi / 180

        private let eye: SIMD3<Float>
        private let right: SIMD3<Float>
        private let up: SIMD3<Float>
        private let ahead: SIMD3<Float>
        private let heading: (right: SIMD3<Float>, forward: SIMD3<Float>)
        private let size: CGSize

        init(pose: simd_float4x4, size: CGSize) {
            heading = ScanMap.axes(of: pose)
            right = heading.right
            ahead = heading.forward * cos(Self.tilt) - SIMD3(0, 1, 0) * sin(Self.tilt)
            up = simd_cross(right, ahead)
            eye = pose.position - ahead * Self.distance
            self.size = size
        }

        /// Where a point lands in the map, and how many screen points one metre covers there.
        func project(_ point: SIMD3<Float>) -> (spot: CGPoint, scale: CGFloat)? {
            let offset = point - eye
            let depth = simd_dot(offset, ahead)
            guard depth > 0.5 else { return nil }
            let scale = size.height * 0.95 / CGFloat(depth)
            return (
                CGPoint(
                    x: size.width / 2 + CGFloat(simd_dot(offset, right)) * scale,
                    y: size.height / 2 - CGFloat(simd_dot(offset, up)) * scale),
                scale
            )
        }

        /// Clockwise turn, in radians, from the way the phone faces now to the way a photo faced.
        func turn(of photo: simd_float4x4) -> Double {
            let other = ScanMap.axes(of: photo).forward
            return atan2(
                Double(simd_dot(other, heading.right)), Double(simd_dot(other, heading.forward)))
        }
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
