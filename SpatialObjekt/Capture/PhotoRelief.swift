import simd

struct PhotoRelief {
    static let columns = 48
    static let rows = 36
    private static let smallestPiece = 40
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

        func depth(from eye: SIMD3<Float>, along ray: SIMD3<Float>, margin: Float = 0) -> Float? {
            let start = toPlane * SIMD4(eye, 1)
            let step = toPlane * SIMD4(ray, 0)
            guard abs(step.y) > 0.05 else { return nil }
            let depth = -start.y / step.y
            let hit = start + step * depth
            guard depth > 0.1, abs(hit.x) < half.x + margin, abs(hit.z) < half.y + margin else { return nil }
            return depth
        }
    }

    static func make(
        frames: [ScanFile.Frame], planes: [ScanFile.Plane], points: [SIMD3<Float>],
        maps: [String: DepthMap] = [:]
    ) -> [PhotoRelief] {
        let flats = flats(planes)
        var sheets: [Sheet] = []
        var reliefs: [PhotoRelief] = []
        for frame in frames {
            guard let pose = simd_float4x4(values: frame.transform) else { continue }
            let map = maps[frame.file]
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
                    let ray = view.ray(at: pixel)
                    let measured = map?.sureDepth(at: spot)
                    let near = measured.map { (depth: $0, gap: Float(0)) }
                        ?? depth(at: pixel, from: known, width: view.size.x)
                    let flat = flats.compactMap { $0.depth(from: view.position, along: ray) }.min()
                    let isFlat = flat.map { flat in
                        guard let near else { return true }
                        let share: Float = measured == nil ? 0.8 : 0.9
                        return near.depth > flat * share
                    } ?? false
                    var snapped: Float?
                    if let near {
                        var least = near.depth * 0.12
                        for flat in flats {
                            guard let depth = flat.depth(from: view.position, along: ray, margin: 1.5) else { continue }
                            let gap = abs(depth - near.depth)
                            if gap < least { (snapped, least) = (depth, gap) }
                        }
                    }
                    let distance = isFlat ? flat! : snapped ?? near?.depth ?? unknownDepth / simd_length(ray)
                    let position = view.position + ray * distance
                    sheet.depths.append(distance)
                    positions.append(position)
                    spots.append(spot)
                    let isKnown = flats.isEmpty && maps.isEmpty || near.map { $0.gap < view.size.x * 0.12 } ?? false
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

    struct Builder {
        private var sheets: [Sheet] = []

        mutating func add(_ map: DepthMap, planes: [ScanFile.Plane]) -> PhotoRelief? {
            let flats = PhotoRelief.flats(planes)
            let view = map.view
            var sheet = Sheet(view: view, depths: [])
            var positions: [SIMD3<Float>] = []
            var spots: [SIMD2<Float>] = []
            var needed: [Bool] = []
            for row in 0...rows {
                for column in 0...columns {
                    let spot = SIMD2(Float(column) / Float(columns), Float(row) / Float(rows))
                    let ray = view.ray(at: spot * view.size)
                    spots.append(spot)
                    var distance = map.sureDepth(at: spot, needed: 13)
                    let flat = flats.compactMap { $0.depth(from: view.position, along: ray) }.min()
                    if let flat, distance ?? .infinity > flat * 0.88 { distance = flat }
                    sheet.depths.append(distance ?? .infinity)
                    let position = view.position + ray * (distance ?? 0)
                    positions.append(position)
                    needed.append(distance != nil && !sheets.contains { $0.shows(position) })
                }
            }
            let kept = PhotoRelief.triangles(depths: sheet.depths, needed: needed)
            guard !kept.isEmpty else { return nil }
            sheets.append(sheet)
            return PhotoRelief(file: "", positions: positions, textureSpots: spots, triangles: kept)
        }
    }

    private static func flats(_ planes: [ScanFile.Plane]) -> [Flat] {
        planes.compactMap { plane in
            simd_float4x4(values: plane.transform).map {
                Flat(toPlane: $0.inverse, half: [plane.width / 2, plane.length / 2])
            }
        }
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
        var isKept = [Bool](repeating: false, count: columns * rows)
        for row in 0..<rows {
            for column in 0..<columns {
                let around = corners(row, column)
                let near = around.map { depths[$0] }.min()!
                let far = around.map { depths[$0] }.max()!
                isKept[row * columns + column] = around.contains { needed[$0] } && far < near * 1.12
            }
        }
        return pieces(isKept).filter { $0.count >= smallestPiece }.flatMap { $0 }.flatMap { cell in
            let corner = corners(cell / columns, cell % columns)
            return [corner[0], corner[2], corner[1], corner[1], corner[2], corner[3]].map(Int32.init)
        }
    }

    private static func corners(_ row: Int, _ column: Int) -> [Int] {
        let first = row * (columns + 1) + column
        return [first, first + 1, first + columns + 1, first + columns + 2]
    }

    private static func pieces(_ isKept: [Bool]) -> [[Int]] {
        var isWaiting = isKept
        var pieces: [[Int]] = []
        for start in isKept.indices where isWaiting[start] {
            isWaiting[start] = false
            var piece = [start]
            var next = 0
            while next < piece.count {
                let cell = piece[next], row = cell / columns, column = cell % columns
                next += 1
                for (r, c) in [(row - 1, column), (row + 1, column), (row, column - 1), (row, column + 1)]
                where r >= 0 && r < rows && c >= 0 && c < columns && isWaiting[r * columns + c] {
                    isWaiting[r * columns + c] = false
                    piece.append(r * columns + c)
                }
            }
            pieces.append(piece)
        }
        return pieces
    }
}
