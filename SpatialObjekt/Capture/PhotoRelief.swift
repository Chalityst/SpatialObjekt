import simd

struct PhotoRelief {
    static let columns = 32
    static let rows = 24
    private static let mostPhotos = 48
    private static let unknownDepth: Float = 2.5

    var file: String
    var positions: [SIMD3<Float>]
    var textureSpots: [SIMD2<Float>]
    var triangles: [Int32]

    private struct Sheet {
        var view: Coverage.Photo
        var depths: [Float]

        func shows(_ point: SIMD3<Float>) -> Bool {
            guard let pixel = view.project(point), pixel.x >= 0, pixel.y >= 0,
                  pixel.x <= view.size.x, pixel.y <= view.size.y else { return false }
            let column = Int((pixel.x / view.size.x * Float(PhotoRelief.columns)).rounded())
            let row = Int((pixel.y / view.size.y * Float(PhotoRelief.rows)).rounded())
            let own = depths[row * (PhotoRelief.columns + 1) + column]
            return abs(simd_dot(point - view.position, view.forward) - own) < own * 0.3
        }
    }

    private struct Flat {
        var toPlane: simd_float4x4
        var half: SIMD2<Float>

        func depth(from eye: SIMD3<Float>, along ray: SIMD3<Float>) -> Float? {
            let start = toPlane * SIMD4(eye, 1)
            let step = toPlane * SIMD4(ray, 0)
            guard abs(step.y) > 0.05 else { return nil }
            let depth = -start.y / step.y
            let hit = start + step * depth
            guard depth > 0.1, abs(hit.x) < half.x, abs(hit.z) < half.y else { return nil }
            return depth
        }
    }

    static func make(
        frames: [ScanFile.Frame], planes: [ScanFile.Plane], points: [SIMD3<Float>]
    ) -> [PhotoRelief] {
        let flats = planes.compactMap { plane in
            simd_float4x4(values: plane.transform).map {
                Flat(toPlane: $0.inverse, half: [plane.width / 2, plane.length / 2])
            }
        }
        var sheets: [Sheet] = []
        var reliefs: [PhotoRelief] = []
        for (frame, pose) in spread(frames) {
            let view = Coverage.Photo(frame, pose: pose)
            let known = points.compactMap { point -> (pixel: SIMD2<Float>, depth: Float)? in
                guard view.sees(point), let pixel = view.project(point) else { return nil }
                return (pixel, simd_dot(point - view.position, view.forward))
            }
            var sheet = Sheet(view: view, depths: [])
            var positions: [SIMD3<Float>] = []
            var spots: [SIMD2<Float>] = []
            var needed: [Bool] = []
            for row in 0...rows {
                for column in 0...columns {
                    let spot = SIMD2(Float(column) / Float(columns), Float(row) / Float(rows))
                    let pixel = spot * view.size
                    let flatRay = (pixel - view.center) / view.focal
                    let flatRay3 = SIMD3(flatRay, 1)
                    let turned = pose * SIMD4(flatRay.x, -flatRay.y, -1, 0)
                    let ray = SIMD3(turned.x, turned.y, turned.z)
                    let near = depth(at: pixel, from: known, width: view.size.x)
                    let flat = flats.compactMap { $0.depth(from: view.position, along: ray) }.min()
                    let isFlat = flat.map { near == nil || near!.depth > $0 * 0.8 } ?? false
                    let distance = isFlat ? flat! : near?.depth ?? unknownDepth / simd_length(flatRay3)
                    let position = view.position + ray * distance
                    sheet.depths.append(distance)
                    positions.append(position)
                    spots.append(spot)
                    let isKnown = flats.isEmpty || near.map { $0.gap < view.size.x * 0.12 } ?? false
                    needed.append(!isFlat && isKnown && !sheets.contains { $0.shows(position) })
                }
            }
            let kept = triangles(depths: sheet.depths, needed: needed)
            sheets.append(sheet)
            if !kept.isEmpty {
                reliefs.append(PhotoRelief(
                    file: frame.file, positions: positions, textureSpots: spots, triangles: kept))
            }
        }
        return reliefs
    }

    private static func spread(_ frames: [ScanFile.Frame]) -> [(ScanFile.Frame, simd_float4x4)] {
        var chosen: [(ScanFile.Frame, simd_float4x4)] = []
        for frame in frames where chosen.count < mostPhotos {
            guard let pose = simd_float4x4(values: frame.transform) else { continue }
            let isNew = chosen.allSatisfy {
                simd_distance($0.1.position, pose.position) > 0.6 || CaptureGate.angle(from: $0.1, to: pose) > 0.3
            }
            if isNew { chosen.append((frame, pose)) }
        }
        return chosen
    }

    private static func depth(
        at pixel: SIMD2<Float>, from known: [(pixel: SIMD2<Float>, depth: Float)], width: Float
    ) -> (depth: Float, gap: Float)? {
        guard !known.isEmpty else { return nil }
        var nearest: [(distance: Float, depth: Float)] = []
        for point in known {
            let distance = simd_distance_squared(point.pixel, pixel)
            if nearest.count == 12, distance >= nearest[11].distance { continue }
            let place = nearest.firstIndex { $0.distance > distance } ?? nearest.count
            nearest.insert((distance, point.depth), at: place)
            if nearest.count > 12 { nearest.removeLast() }
        }
        let softness = (width * 0.05) * (width * 0.05)
        var total: Float = 0
        var weights: Float = 0
        for point in nearest {
            let weight = 1 / (point.distance + softness)
            total += weight / point.depth
            weights += weight
        }
        return (weights / total, nearest[0].distance.squareRoot())
    }

    private static func triangles(depths: [Float], needed: [Bool]) -> [Int32] {
        var result: [Int32] = []
        for row in 0..<rows {
            for column in 0..<columns {
                let a = row * (columns + 1) + column
                let corners = [a, a + 1, a + columns + 1, a + columns + 2]
                let near = corners.map { depths[$0] }.min()!
                let far = corners.map { depths[$0] }.max()!
                guard corners.contains(where: { needed[$0] }), far < near * 1.4 else { continue }
                result += [corners[0], corners[2], corners[1], corners[1], corners[2], corners[3]].map(Int32.init)
            }
        }
        return result
    }
}
