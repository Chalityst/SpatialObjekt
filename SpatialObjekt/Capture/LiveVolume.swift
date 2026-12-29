import simd

struct LiveVolume {
    static let side = 16
    private static let whole = Float(Int16.max)
    private static let padded = side + 2

    struct Mesh {
        var positions: [SIMD3<Float>]
        var triangles: [Int32]
    }

    private struct Block {
        var distances = [Int16](repeating: Int16.max, count: side * side * side)
        var weights = [UInt8](repeating: 0, count: side * side * side)
    }

    let cell: Float
    let farthest: Float
    private let reach: Float
    private let seenEnough: UInt8
    private let trustsNear: Bool
    private var blocks: [SIMD3<Int32>: Block] = [:]

    init(cell: Float = 0.04, farthest: Float = 5, seenEnough: UInt8 = 2, trustsNear: Bool = false) {
        self.cell = cell
        self.farthest = farthest
        self.seenEnough = seenEnough
        self.trustsNear = trustsNear
        reach = cell * 3
    }

    var keys: [SIMD3<Int32>] { Array(blocks.keys) }

    mutating func add(_ map: DepthMap, planes: [ScanFile.Plane]) -> [SIMD3<Int32>: Mesh] {
        let touched = fuse(map, planes: planes)
        var changed = touched
        for key in touched {
            for x in Int32(-1)...1 {
                for y in Int32(-1)...1 {
                    for z in Int32(-1)...1 {
                        let near = key &+ SIMD3(x, y, z)
                        if blocks[near] != nil { changed.insert(near) }
                    }
                }
            }
        }
        var meshes: [SIMD3<Int32>: Mesh] = [:]
        for key in changed { meshes[key] = mesh(key) }
        return meshes
    }

    @discardableResult
    mutating func fuse(_ map: DepthMap, planes: [ScanFile.Plane]) -> Set<SIMD3<Int32>> {
        let depths = steady(map, planes: planes)
        var touched = seen(map, depths)
        for key in blocks.keys where !touched.contains(key) && isInView(key, map.view) { touched.insert(key) }
        for key in touched {
            var block = blocks.removeValue(forKey: key) ?? Block()
            fuse(&block, key, map, depths)
            blocks[key] = block
        }
        return touched
    }

    private func steady(_ map: DepthMap, planes: [ScanFile.Plane]) -> [Float] {
        let width = DepthMap.width, height = map.height
        let flats = PhotoRelief.flats(planes)
        let sure = Self.sums(map.isSure, width, height)
        var steady = [Float](repeating: 0, count: width * height)
        var nearest = [Float](repeating: .infinity, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let i = y * width + x
                if map.isSure[i], Self.count(sure, x, y, 2, width, height) >= 13 { steady[i] = map.depths[i] }
                guard !flats.isEmpty else { continue }
                let ray = map.view.ray(at: SIMD2(Float(x) + 0.5, Float(y) + 0.5))
                for flat in flats {
                    if let own = flat.depth(from: map.view.position, along: ray) { nearest[i] = min(nearest[i], own) }
                }
            }
        }
        let isInFront = steady.indices.map { steady[$0] > 0 && steady[$0] < nearest[$0] * 0.85 }
        let inFront = flats.isEmpty ? [] : Self.sums(isInFront, width, height)
        for i in steady.indices {
            let depth = steady[i], plane = nearest[i]
            if plane < .infinity {
                if depth == 0 {
                    let isBesideObject = map.depths[i] < plane * 0.85
                        && Self.count(inFront, i % width, i / width, 6, width, height) >= 8
                    if !isBesideObject { steady[i] = plane }
                } else if depth > plane * 0.92, depth < plane * 1.25 {
                    steady[i] = plane
                }
            }
            if steady[i] > farthest { steady[i] = 0 }
        }
        return steady
    }

    private static func sums(_ flags: [Bool], _ width: Int, _ height: Int) -> [Int32] {
        var sums = [Int32](repeating: 0, count: (width + 1) * (height + 1))
        for y in 0..<height {
            var row: Int32 = 0
            for x in 0..<width {
                row += flags[y * width + x] ? 1 : 0
                sums[(y + 1) * (width + 1) + x + 1] = sums[y * (width + 1) + x + 1] + row
            }
        }
        return sums
    }

    private static func count(
        _ sums: [Int32], _ x: Int, _ y: Int, _ reach: Int, _ width: Int, _ height: Int
    ) -> Int32 {
        let left = max(0, x - reach), right = min(width, x + reach + 1)
        let top = max(0, y - reach) * (width + 1), bottom = min(height, y + reach + 1) * (width + 1)
        let below = sums[bottom + right] - sums[bottom + left]
        let above = sums[top + right] - sums[top + left]
        return below - above
    }

    private func seen(_ map: DepthMap, _ depths: [Float]) -> Set<SIMD3<Int32>> {
        var found: Set<SIMD3<Int32>> = []
        let size = cell * Float(Self.side)
        for y in stride(from: 0, to: map.height, by: 2) {
            for x in stride(from: 0, to: DepthMap.width, by: 2) {
                let depth = depths[y * DepthMap.width + x]
                guard depth > 0 else { continue }
                let ray = map.view.ray(at: SIMD2(Float(x) + 0.5, Float(y) + 0.5))
                for step in [-reach, 0, reach] {
                    let point = map.view.position + ray * (depth + step)
                    found.insert(SIMD3<Int32>((point / size).rounded(.down)))
                }
            }
        }
        return found
    }

    private func isInView(_ key: SIMD3<Int32>, _ view: Coverage.Photo) -> Bool {
        let size = cell * Float(Self.side)
        let middle = (SIMD3<Float>(key) + 0.5) * size
        let radius = size * 0.87
        guard simd_distance(middle, view.position) < farthest + radius else { return false }
        let local = view.worldToCamera * SIMD4(middle, 1)
        let depth = -local.z
        guard depth > -radius else { return false }
        let slope = SIMD2(view.size.x - view.center.x, view.size.y - view.center.y) / view.focal
        let other = view.center / view.focal
        let wide = SIMD2(max(slope.x, other.x), max(slope.y, other.y))
        let margin = SIMD2(radius, radius) * (SIMD2<Float>(1, 1) + wide)
        return abs(local.x) < depth * wide.x + margin.x && abs(local.y) < depth * wide.y + margin.y
    }

    private func fuse(_ block: inout Block, _ key: SIMD3<Int32>, _ map: DepthMap, _ depths: [Float]) {
        let side = Self.side, mostWeight: Float = trustsNear ? 60 : 6, whole = Self.whole
        let view = map.view, matrix = view.worldToCamera
        let corner = SIMD3<Float>(key) * Float(side)
        let step = matrix.columns.0 * cell
        for z in 0..<side {
            for y in 0..<side {
                let start = (corner + SIMD3(0, Float(y), Float(z))) * cell
                var local = matrix * SIMD4(start, 1)
                for x in 0..<side {
                    defer { local += step }
                    let depth = -local.z
                    guard depth > 0.1 else { continue }
                    let column = local.x / depth * view.focal.x + view.center.x
                    let row = -local.y / depth * view.focal.y + view.center.y
                    guard column >= 0, row >= 0, column < Float(DepthMap.width), row < Float(map.height) else { continue }
                    let surface = depths[Int(row) * DepthMap.width + Int(column)]
                    guard surface > 0, surface - depth > -reach else { continue }
                    let i = (z * side + y) * side + x
                    let distance = min((surface - depth) / reach, 1)
                    let weight = Float(block.weights[i])
                    let added: Float = trustsNear ? max(1, min(16, (40 / (surface * surface)).rounded())) : 1
                    let sum = Float(block.distances[i]) * weight + distance * whole * added
                    let mean = sum / (weight + added)
                    block.distances[i] = Int16(mean.rounded())
                    block.weights[i] = UInt8(min(weight + added, mostWeight))
                }
            }
        }
    }

    private func values(around key: SIMD3<Int32>) -> [Float] {
        let padded = Self.padded, side = Self.side
        var values = [Float](repeating: .nan, count: padded * padded * padded)
        func spans(_ offset: Int32) -> (to: Range<Int>, from: Int) {
            offset < 0 ? (0..<1, side - 1) : offset == 0 ? (1..<(side + 1), 0) : ((side + 1)..<(side + 2), 0)
        }
        for dz in Int32(-1)...1 {
            for dy in Int32(-1)...1 {
                for dx in Int32(-1)...1 {
                    guard let block = blocks[key &+ SIMD3(dx, dy, dz)] else { continue }
                    let xs = spans(dx), ys = spans(dy), zs = spans(dz)
                    for z in zs.to {
                        for y in ys.to {
                            let row = ((z - zs.to.lowerBound + zs.from) * side + y - ys.to.lowerBound + ys.from) * side
                            for x in xs.to {
                                let from = row + x - xs.to.lowerBound + xs.from
                                if block.weights[from] >= seenEnough {
                                    values[(z * padded + y) * padded + x] = Float(block.distances[from])
                                }
                            }
                        }
                    }
                }
            }
        }
        return values
    }

    func mesh(_ key: SIMD3<Int32>) -> Mesh {
        let values = values(around: key)
        let n = Self.padded, steps = [1, n, n * n]
        let axes: [SIMD3<Float>] = [[1, 0, 0], [0, 1, 0], [0, 0, 1]]
        var corners: [(index: Int, place: SIMD3<Float>)] = []
        for i in 0..<8 {
            let x = i & 1, y = i >> 1 & 1, z = i >> 2
            corners.append((x + y * n + z * n * n, SIMD3(Float(x), Float(y), Float(z))))
        }
        var edges: [(Int, Int)] = []
        for i in 0..<8 {
            for bit in [1, 2, 4] where i & bit == 0 { edges.append((i, i | bit)) }
        }
        let origin = (SIMD3<Float>(key) * Float(Self.side) - 1) * cell
        var vertices = [Int32](repeating: -1, count: n * n * n)
        var result = Mesh(positions: [], triangles: [])
        var own = [Float](repeating: 0, count: 8)

        for z in 0..<(n - 1) {
            for y in 0..<(n - 1) {
                for x in 0..<(n - 1) {
                    let at = (z * n + y) * n + x
                    var inside = 0
                    var isKnown = true
                    for i in 0..<8 {
                        own[i] = values[at + corners[i].index]
                        if own[i].isNaN {
                            isKnown = false
                            break
                        }
                        if own[i] < 0 { inside += 1 }
                    }
                    guard isKnown, inside > 0, inside < 8 else { continue }
                    var sum = SIMD3<Float>.zero
                    var count: Float = 0
                    for (a, b) in edges where (own[a] < 0) != (own[b] < 0) {
                        let share = own[a] / (own[a] - own[b])
                        sum += corners[a].place + (corners[b].place - corners[a].place) * share
                        count += 1
                    }
                    vertices[at] = Int32(result.positions.count)
                    let place = SIMD3<Float>(Float(x), Float(y), Float(z)) + sum / count
                    result.positions.append(origin + place * cell)
                }
            }
        }
        guard !result.positions.isEmpty else { return result }

        for z in 1...Self.side {
            for y in 1...Self.side {
                for x in 1...Self.side {
                    let at = (z * n + y) * n + x
                    let value = values[at]
                    guard !value.isNaN else { continue }
                    for axis in axes.indices {
                        let next = values[at + steps[axis]]
                        guard !next.isNaN, (value < 0) != (next < 0) else { continue }
                        let u = steps[(axis + 1) % 3], v = steps[(axis + 2) % 3]
                        let a = vertices[at - u - v], b = vertices[at - v], c = vertices[at], d = vertices[at - u]
                        guard a >= 0, b >= 0, c >= 0, d >= 0 else { continue }
                        result.triangles += value < 0 ? [a, b, c, a, c, d] : [a, c, b, a, d, c]
                    }
                }
            }
        }
        return result
    }
}
