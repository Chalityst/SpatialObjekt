import simd

enum PlaneFinder {
    private static let thickness: Float = 0.05
    private static let mostPlanes = 8
    private static let reach: Float = 0.8

    private struct Level {
        var height: Float
        var points: [SIMD3<Float>]
    }

    private struct Wall {
        var normal: SIMD3<Float>
        var offset: Float
        var along: SIMD3<Float>
        var from: Float
        var to: Float
        var bottom: Float
        var top: Float
    }

    static func find(in points: [SIMD3<Float>], eyes: [SIMD3<Float>]) -> [ScanFile.Plane] {
        guard points.count >= 60, !eyes.isEmpty else { return [] }
        let eye = eyes.reduce(.zero, +) / Float(eyes.count)
        let enough = max(25, points.count / 100)
        var left = points
        var walls: [Wall] = []
        var levels: [Level] = []
        while walls.count + levels.count < mostPlanes {
            let level = bestLevel(left, enough)
            let wall = bestWall(left, enough)
            if let level, level.points.count >= wall?.count ?? 0 {
                left.removeAll { abs($0.y - level.height) < thickness * 4 }
                if isFilled(level.points.map { [$0.x, $0.z] }) { levels.append(level) }
            } else if let wall {
                let near = left.filter { abs(simd_dot($0, wall.normal) - wall.offset) < thickness }
                left.removeAll { abs(simd_dot($0, wall.normal) - wall.offset) < thickness * 4 }
                if let wall = measured(near, eye) { walls.append(wall) }
            } else {
                break
            }
        }
        return shaped(walls, levels, eye)
    }

    static func without(_ known: [ScanFile.Plane], _ found: [ScanFile.Plane]) -> [ScanFile.Plane] {
        let places = known.compactMap { plane in
            simd_float4x4(values: plane.transform).map { ($0.inverse, plane.width / 2, plane.length / 2) }
        }
        return found.filter { plane in
            guard let place = simd_float4x4(values: plane.transform) else { return false }
            return !places.contains { toKnown, halfWidth, halfLength in
                let local = toKnown * place
                return abs(local.columns.1.y) > 0.95 && abs(local.position.y) < 0.2
                    && abs(local.position.x) < halfWidth + 0.3 && abs(local.position.z) < halfLength + 0.3
            }
        }
    }

    private static func bestLevel(_ points: [SIMD3<Float>], _ enough: Int) -> Level? {
        guard let height = peak(points.map(\.y), enough)?.value else { return nil }
        let near = points.filter { abs($0.y - height) < thickness }
        let middle = near.reduce(0) { $0 + $1.y } / Float(max(near.count, 1))
        return Level(height: middle, points: points.filter { abs($0.y - middle) < thickness })
    }

    private static func bestWall(
        _ points: [SIMD3<Float>], _ enough: Int
    ) -> (normal: SIMD3<Float>, offset: Float, count: Int)? {
        var best: (normal: SIMD3<Float>, offset: Float, count: Int)?
        for step in 0..<60 {
            let angle = Float(step) * .pi / 60
            let normal = SIMD3<Float>(cos(angle), 0, sin(angle))
            if let found = peak(points.map { simd_dot($0, normal) }, enough), found.count > best?.count ?? 0 {
                best = (normal, found.value, found.count)
            }
        }
        return best
    }

    private static func peak(_ values: [Float], _ enough: Int) -> (value: Float, count: Int)? {
        guard let low = values.min(), let high = values.max(), high - low < 200 else { return nil }
        let size = thickness
        var bins = [Int](repeating: 0, count: Int((high - low) / size) + 9)
        for value in values { bins[Int((value - low) / size) + 4] += 1 }
        var best: (value: Float, count: Int)?
        for i in 4..<(bins.count - 4) {
            let count = bins[i] + bins[i + 1]
            let around = bins[i - 3] + bins[i - 2] + bins[i + 3] + bins[i + 4]
            if count >= enough, count > 2 * around + 15, count > best?.count ?? 0 {
                best = (low + Float(i - 3) * size, count)
            }
        }
        return best
    }

    private static func isFilled(_ spots: [SIMD2<Float>]) -> Bool {
        let cells = Set(spots.map { SIMD2<Int32>(($0 / 0.25).rounded(.down)) })
        let x = middleRange(spots.map(\.x)), y = middleRange(spots.map(\.y))
        let area = (x.high - x.low) * (y.high - y.low)
        return area > 0.3 && Float(cells.count) * 0.0625 > area * 0.2
    }

    private static func middleRange(_ values: [Float]) -> (low: Float, high: Float) {
        let sorted = values.sorted()
        let cut = sorted.count / 40
        return (sorted[cut], sorted[sorted.count - 1 - cut])
    }

    private static func measured(_ points: [SIMD3<Float>], _ eye: SIMD3<Float>) -> Wall? {
        guard points.count >= 10 else { return nil }
        let middle = points.reduce(.zero, +) / Float(points.count)
        var xx: Float = 0, xz: Float = 0, zz: Float = 0
        for point in points {
            let offset = point - middle
            xx += offset.x * offset.x
            xz += offset.x * offset.z
            zz += offset.z * offset.z
        }
        let angle = atan2(2 * xz, xx - zz) / 2
        let direction = SIMD3<Float>(cos(angle), 0, sin(angle))
        var normal = SIMD3<Float>(-direction.z, 0, direction.x)
        if simd_dot(eye - middle, normal) < 0 { normal = -normal }
        let along = simd_cross([0, 1, 0], normal)
        let spots = points.map { SIMD2(simd_dot($0, along), $0.y) }
        guard isFilled(spots) else { return nil }
        let across = middleRange(spots.map(\.x)), upright = middleRange(spots.map(\.y))
        return Wall(
            normal: normal, offset: simd_dot(middle, normal), along: along,
            from: across.low, to: across.high, bottom: upright.low, top: upright.high)
    }

    private static func shaped(_ walls: [Wall], _ levels: [Level], _ eye: SIMD3<Float>) -> [ScanFile.Plane] {
        let floor = levels.filter { $0.height < eye.y - 0.5 }.map(\.height).min()
        let top = walls.map(\.top).max() ?? 0
        var planes: [ScanFile.Plane] = []
        for wall in walls {
            var wall = wall
            if let floor, wall.bottom - floor < 1.2 { wall.bottom = floor }
            if top - wall.top < reach { wall.top = top }
            let ends = snapped(wall.from, wall.to, to: walls, along: wall.along)
            wall.from = ends.low
            wall.to = ends.high
            let sideways: Float = (wall.from + wall.to) / 2
            var center: SIMD3<Float> = wall.normal * wall.offset
            center += wall.along * sideways
            center.y += (wall.bottom + wall.top) / 2
            planes.append(plane(
                "vertical", "wall", x: wall.along, normal: wall.normal, center: center,
                size: [wall.to - wall.from, wall.top - wall.bottom]))
        }
        let x = walls.max { $0.to - $0.from < $1.to - $1.from }?.along ?? [1, 0, 0]
        let z = simd_cross(x, [0, 1, 0])
        for level in levels {
            let isFloor = level.height == floor
            var across = middleRange(level.points.map { simd_dot($0, x) })
            var deep = middleRange(level.points.map { simd_dot($0, z) })
            if isFloor {
                across = snapped(across.low, across.high, to: walls, along: x)
                deep = snapped(deep.low, deep.high, to: walls, along: z)
            }
            let isCeiling = level.height > eye.y + 0.3
            let kind = isFloor ? "floor" : isCeiling ? "ceiling" : "table"
            let size = SIMD2<Float>(across.high - across.low, deep.high - deep.low)
            var center: SIMD3<Float> = x * ((across.low + across.high) / 2)
            center += z * ((deep.low + deep.high) / 2)
            center.y += level.height
            planes.append(plane("horizontal", kind, x: x, normal: [0, 1, 0], center: center, size: size))
        }
        return planes
    }

    private static func snapped(
        _ low: Float, _ high: Float, to walls: [Wall], along: SIMD3<Float>
    ) -> (low: Float, high: Float) {
        var ends = (low: low, high: high)
        for wall in walls {
            let facing = simd_dot(wall.normal, along)
            guard abs(facing) > 0.9 else { continue }
            let place = wall.offset / facing
            if facing > 0, abs(place - low) < reach { ends.low = place }
            if facing < 0, abs(place - high) < reach { ends.high = place }
        }
        return ends.low < ends.high ? ends : (low, high)
    }

    private static func plane(
        _ alignment: String, _ classification: String, x: SIMD3<Float>, normal: SIMD3<Float>,
        center: SIMD3<Float>, size: SIMD2<Float>
    ) -> ScanFile.Plane {
        let transform = simd_float4x4(
            SIMD4(x, 0), SIMD4(normal, 0), SIMD4(simd_cross(x, normal), 0), SIMD4(center, 1))
        return ScanFile.Plane(
            alignment: alignment, classification: classification, width: size.x, length: size.y,
            transform: transform.values)
    }
}
