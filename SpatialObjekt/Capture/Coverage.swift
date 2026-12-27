import CoreGraphics
import simd

/// Works out which parts of the screen the photos so far already cover.
///
/// The iPhone XS Max has no depth sensor, so distance comes from ARKit's tracked points. That makes
/// this a guide for the person scanning, not a measurement: it can't see that something is hidden.
struct Coverage {
    struct Photo {
        var worldToCamera: simd_float4x4
        var position: SIMD3<Float>
        var focal: SIMD2<Float>
        var center: SIMD2<Float>
        var size: SIMD2<Float>

        init(_ frame: ScanFile.Frame, pose: simd_float4x4) {
            worldToCamera = pose.inverse
            position = pose.position
            focal = [frame.fx, frame.fy]
            center = [frame.cx, frame.cy]
            size = [Float(frame.width), Float(frame.height)]
        }

        /// Where the point lands in the photo, which may be outside it. Nothing if it is behind.
        func project(_ point: SIMD3<Float>) -> SIMD2<Float>? {
            let local = worldToCamera * SIMD4(point, 1)
            let depth = -local.z
            return depth > 0.1 ? SIMD2(local.x, -local.y) / depth * focal + center : nil
        }

        func sees(_ point: SIMD3<Float>) -> Bool {
            guard let pixel = project(point) else { return false }
            return pixel.x >= 0 && pixel.y >= 0 && pixel.x < size.x && pixel.y < size.y
        }
    }

    /// Depth needs the same spot in photos from at least two places.
    static func isCovered(_ point: SIMD3<Float>, from eye: SIMD3<Float>, by photos: [Photo]) -> Bool {
        let distance = simd_distance(point, eye)
        let view = (point - eye) / max(distance, 0.001)
        var count = 0
        for photo in photos {
            let offset = point - photo.position
            let photoDistance = simd_length(offset)
            // A photo from much further away, or from a very different side, lacks the detail.
            guard photoDistance < max(distance * 2, 1),
                  simd_dot(offset / max(photoDistance, 0.001), view) > 0.6,
                  photo.sees(point) else { continue }
            count += 1
            if count == 2 { return true }
        }
        return false
    }

    /// Distance to use at a spot on the screen, from the tracked points drawn nearest to it.
    static func depth(at spot: CGPoint, near points: [(spot: CGPoint, depth: Float)], fallback: Float) -> Float {
        var nearest: [(distance: CGFloat, depth: Float)] = []
        for point in points {
            let distance = hypot(point.spot.x - spot.x, point.spot.y - spot.y)
            if nearest.count < 3 {
                nearest.append((distance, point.depth))
            } else if let worst = nearest.indices.max(by: { nearest[$0].distance < nearest[$1].distance }),
                      distance < nearest[worst].distance {
                nearest[worst] = (distance, point.depth)
            }
        }
        guard !nearest.isEmpty else { return fallback }
        return nearest.map(\.depth).sorted()[nearest.count / 2]
    }
}

/// Which cells of a grid over the screen still need photos, row by row.
struct CoverageGrid: Equatable {
    static let columns = 12
    static let rows = 24

    var covered = [Bool](repeating: false, count: columns * rows)
}
