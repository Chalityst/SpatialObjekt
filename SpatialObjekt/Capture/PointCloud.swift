import simd

struct PointCloud {
    static let maximum = 20_000
    static let farthest: Float = 8
    private static let sightingsNeeded: UInt8 = 6

    private(set) var points: [MapPoint] = []
    private var taken: Set<SIMD3<Int32>> = []
    private var sightings: [SIMD3<Int32>: UInt8] = [:]

    mutating func newPoints(in seen: [SIMD3<Float>]) -> [SIMD3<Float>] {
        guard points.count < Self.maximum else { return [] }
        for area in Set(seen.map(Self.area)) {
            sightings[area] = min(sightings[area, default: 0] + 1, Self.sightingsNeeded)
        }
        return seen.filter {
            sightings[Self.area($0)] == Self.sightingsNeeded && taken.insert(Self.cell($0, 0.04)).inserted
        }
    }

    mutating func add(_ new: [MapPoint]) {
        points += new
    }

    static func withoutStrays(_ points: [MapPoint]) -> [MapPoint] {
        var counts: [SIMD3<Int32>: Int] = [:]
        for point in points { counts[area(point.position), default: 0] += 1 }
        let needed = points.count < 300 ? 2 : 5
        return points.filter { point in
            let middle = area(point.position)
            var near = 0
            for x in Int32(-1)...1 {
                for y in Int32(-1)...1 {
                    for z in Int32(-1)...1 { near += counts[middle &+ SIMD3(x, y, z)] ?? 0 }
                }
            }
            return near >= needed
        }
    }

    static func off(_ planes: [ScanFile.Plane], _ points: [MapPoint]) -> [MapPoint] {
        let areas = planes.compactMap { plane in
            simd_float4x4(values: plane.transform).map { ($0.inverse, plane.width / 2, plane.length / 2) }
        }
        return points.filter { point in
            !areas.contains { toPlane, halfWidth, halfLength in
                let local = toPlane * SIMD4(point.position, 1)
                return abs(local.y) < 0.06 && abs(local.x) < halfWidth && abs(local.z) < halfLength
            }
        }
    }

    private static func area(_ point: SIMD3<Float>) -> SIMD3<Int32> { cell(point, 0.1) }

    private static func cell(_ point: SIMD3<Float>, _ size: Float) -> SIMD3<Int32> {
        SIMD3<Int32>((point / size).rounded(.down))
    }
}
