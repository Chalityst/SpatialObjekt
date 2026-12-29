import simd

struct LiveVolume {
    static let side = 16
    private static let whole = Float(Int16.max)
    private static let padded = side + 2
    private static let sizes: [Int32] = [8, 4, 2, 1]
    private static let flatness: Float = 0.6

    struct Mesh {
        var positions: [SIMD3<Float>]
        var triangles: [Int32]
        var cells: [Int32] = []
        var normals: [SIMD3<Float>] = []
    }

    private struct Corner: Hashable {
        var block: SIMD3<Int32>
        var id: Int32
    }

    private struct Joined {
        var ids: [Int32: Int32] = [:]
        var places: [Int32: SIMD3<Float>] = [:]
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
        return joined(Array(changed))
    }

    private func joined(_ keys: [SIMD3<Int32>]) -> [SIMD3<Int32>: Mesh] {
        let fine = PhotoDepth.parallel(keys.count) { mesh(keys[$0]) }.map { $0 ?? Mesh(positions: [], triangles: []) }
        var needed = Set<SIMD3<Int32>>()
        for (key, mesh) in zip(keys, fine) {
            for cell in mesh.cells { needed.insert(key &+ Self.home(cell).block) }
        }
        var known = Dictionary(uniqueKeysWithValues: zip(keys, fine))
        let others = needed.filter { known[$0] == nil }
        let extra = PhotoDepth.parallel(others.count) { [others = Array(others)] in (others[$0], mesh(others[$0])) }
        for (key, mesh) in extra.compactMap({ $0 }) { known[key] = mesh }
        var groups: [SIMD3<Int32>: Joined] = [:]
        for key in needed { groups[key] = known[key].map(join) }

        var result: [SIMD3<Int32>: Mesh] = [:]
        for (key, mesh) in zip(keys, fine) { result[key] = coarse(mesh, key, groups) }
        return result
    }

    private static func home(_ cell: Int32) -> (block: SIMD3<Int32>, cell: SIMD3<Int32>) {
        let n = Int32(padded), last = Int32(side - 1)
        let place = SIMD3(cell % n, cell / n % n, cell / (n * n))
        var block = SIMD3<Int32>.zero, local = place &- 1
        for axis in 0..<3 where place[axis] == 0 {
            block[axis] = -1
            local[axis] = last
        }
        return (block, local)
    }

    private static func id(_ cell: SIMD3<Int32>) -> Int32 {
        (cell.z * Int32(side) + cell.y) * Int32(side) + cell.x
    }

    private func join(_ mesh: Mesh) -> Joined {
        var joined = Joined()
        var left: [Int] = []
        var locals = [SIMD3<Int32>](repeating: .zero, count: mesh.cells.count)
        for (i, cell) in mesh.cells.enumerated() {
            let home = Self.home(cell)
            guard home.block == .zero else { continue }
            locals[i] = home.cell
            left.append(i)
        }
        for size in Self.sizes {
            var groups: [SIMD3<Int32>: [Int]] = [:]
            for i in left { groups[locals[i] / size, default: []].append(i) }
            left = []
            for (group, members) in groups {
                guard let middle = flatMiddle(members, mesh, size: size) else {
                    left += members
                    continue
                }
                let id = Self.id(group &* size)
                joined.places[id] = middle
                for i in members { joined.ids[Self.id(locals[i])] = id }
            }
        }
        return joined
    }

    private func flatMiddle(_ members: [Int], _ mesh: Mesh, size: Int32) -> SIMD3<Float>? {
        if size == 1 { return mesh.positions[members[0]] }
        guard members.count * 10 >= Int(size * size) * 7 else { return nil }
        var middle = SIMD3<Float>.zero, normal = SIMD3<Float>.zero
        for i in members {
            middle += mesh.positions[i]
            normal += mesh.normals[i]
        }
        middle /= Float(members.count)
        guard simd_length(normal) > 0.75 * Float(members.count) else { return nil }
        normal = simd_normalize(normal)
        let limit = cell * Self.flatness
        for i in members where abs(simd_dot(mesh.positions[i] - middle, normal)) > limit { return nil }
        return middle
    }

    private func coarse(_ mesh: Mesh, _ key: SIMD3<Int32>, _ groups: [SIMD3<Int32>: Joined]) -> Mesh {
        var result = Mesh(positions: [], triangles: [])
        var known: [Corner: Int32] = [:]
        let indices = mesh.cells.indices.map { i -> Int32 in
            let home = Self.home(mesh.cells[i])
            let block = key &+ home.block, own = Self.id(home.cell)
            let group = groups[block]
            let id = group?.ids[own] ?? own
            let corner = Corner(block: block, id: id)
            if let index = known[corner] { return index }
            let index = Int32(result.positions.count)
            known[corner] = index
            result.positions.append(group?.places[id] ?? mesh.positions[i])
            return index
        }
        for at in stride(from: 0, to: mesh.triangles.count, by: 3) {
            let a = indices[Int(mesh.triangles[at])]
            let b = indices[Int(mesh.triangles[at + 1])]
            let c = indices[Int(mesh.triangles[at + 2])]
            if a != b, b != c, a != c { result.triangles += [a, b, c] }
        }
        return result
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
        let onlyMeasured = !trustsNear
        let isOnPlane = steady.indices.map { steady[$0] > nearest[$0] * 0.92 && steady[$0] < nearest[$0] * 1.25 }
        let onPlane = flats.isEmpty ? [] : Self.sums(isOnPlane, width, height)
        let inFront = flats.isEmpty ? [] : Self.sums(isInFront, width, height)
        for i in steady.indices {
            let depth = steady[i], plane = nearest[i]
            if plane < .infinity {
                if depth == 0 {
                    let isBesideObject = map.depths[i] < plane * 0.85
                        && Self.count(inFront, i % width, i / width, 6, width, height) >= 8
                    let isMeasured = !onlyMeasured
                        || Self.count(onPlane, i % width, i / width, 6, width, height) >= 17
                    if !isBesideObject, isMeasured { steady[i] = plane }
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
                    result.cells.append(Int32(at))
                    var slope = SIMD3<Float>.zero
                    for i in 0..<8 { slope += own[i] * (corners[i].place * 2 - 1) }
                    result.normals.append(simd_normalize(slope))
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
