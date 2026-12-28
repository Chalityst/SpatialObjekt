import CoreGraphics
import simd

struct Coverage {
    struct Photo {
        static let mostUsefulBlur: Float = 8

        var id: Int
        var blur: Float
        var worldToCamera: simd_float4x4
        var position: SIMD3<Float>
        var forward: SIMD3<Float>
        var cameraToWorld: simd_float4x4
        var focal: SIMD2<Float>
        var center: SIMD2<Float>
        var size: SIMD2<Float>

        init(_ frame: ScanFile.Frame, pose: simd_float4x4, id: Int = 0, blur: Float = 0) {
            self.id = id
            self.blur = blur
            forward = pose.forward
            cameraToWorld = pose
            worldToCamera = pose.inverse
            position = pose.position
            focal = [frame.fx, frame.fy]
            center = [frame.cx, frame.cy]
            size = [Float(frame.width), Float(frame.height)]
        }

        func ray(at pixel: SIMD2<Float>) -> SIMD3<Float> {
            let flat = (pixel - center) / focal
            let turned = cameraToWorld * SIMD4(flat.x, -flat.y, -1, 0)
            return SIMD3(turned.x, turned.y, turned.z)
        }

        func point(at pixel: SIMD2<Float>, depth: Float) -> SIMD3<Float> {
            position + ray(at: pixel) * depth
        }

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

    static func isCovered(_ point: SIMD3<Float>, from eye: SIMD3<Float>, by photos: [Photo]) -> Bool {
        let distance = simd_distance(point, eye)
        let view = (point - eye) / max(distance, 0.001)
        let baseline = max(0.08, distance * 0.03)
        var first: SIMD3<Float>?
        for photo in photos where photo.blur <= Photo.mostUsefulBlur {
            let offset = point - photo.position
            let photoDistance = simd_length(offset)
            guard photoDistance < max(distance * 2, 1),
                  simd_dot(offset / max(photoDistance, 0.001), view) > 0.6,
                  photo.sees(point) else { continue }
            guard let start = first else {
                first = photo.position
                continue
            }
            if simd_distance(start, photo.position) >= baseline { return true }
        }
        return false
    }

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

struct CoverageGrid: Equatable {
    static let columns = 12
    static let rows = 24

    var covered = [Bool](repeating: false, count: columns * rows)

    var uncoveredShare: Float {
        Float(covered.lazy.filter { !$0 }.count) / Float(covered.count)
    }
}
