import Foundation
import simd

struct WorldMesh {
    struct Part {
        var file: String
        var positions: [SIMD3<Float>] = []
        var textureSpots: [SIMD2<Float>] = []
        var triangles: [Int32] = []
        var gain: Float = 1
    }

    private static let cells: ClosedRange<Float> = 0.02...0.08
    private static let smallestPiece = 250

    private struct Eye {
        var file: String
        var view: Coverage.Photo
        var map: DepthMap
    }

    private struct Pick {
        var eye: Int?
        var other: Int?
        var difference: Float = 0
    }

    static func make(maps: [String: DepthMap], frames: [ScanFile.Frame], planes: [ScanFile.Plane]) -> [Part] {
        let cell = cell(for: maps.values)
        var volume = LiveVolume(cell: cell, farthest: PhotoDepth.trusted, seenEnough: 1, trustsNear: true)
        var eyes: [Eye] = []
        for frame in frames {
            guard let map = maps[frame.file], let pose = simd_float4x4(values: frame.transform) else { continue }
            volume.fuse(map, planes: planes)
            eyes.append(Eye(file: frame.file, view: Coverage.Photo(frame, pose: pose), map: map))
        }
        let keys = volume.keys
        let meshes = PhotoDepth.parallel(keys.count) { volume.mesh(keys[$0]) }.compactMap { $0 }
        let pieces = steady(meshes)
        let size = cell * Float(LiveVolume.side)
        let chosen = PhotoDepth.parallel(pieces.count) { index -> [Pick]? in
            let mesh = pieces[index]
            guard let first = mesh.positions.first else { return nil }
            let near = eyes.indices.filter {
                simd_distance(eyes[$0].view.position, first) < PhotoDepth.trusted + size * 2
            }
            return picks(mesh, near, eyes)
        }

        let gains = gains(chosen.flatMap { $0 ?? [] }, count: eyes.count)
        var parts = zip(eyes, gains).map { Part(file: $0.file, gain: $1) }
        for (mesh, picks) in zip(pieces, chosen) {
            guard let picks else { continue }
            var added: [SIMD2<Int32>: Int32] = [:]
            for (triangle, pick) in picks.enumerated() {
                guard let eye = pick.eye else { continue }
                for corner in mesh.triangles[(triangle * 3)..<(triangle * 3 + 3)] {
                    let key = SIMD2(Int32(eye), corner)
                    if let known = added[key] {
                        parts[eye].triangles.append(known)
                        continue
                    }
                    let position = mesh.positions[Int(corner)]
                    let view = eyes[eye].view
                    let next = Int32(parts[eye].positions.count)
                    added[key] = next
                    parts[eye].positions.append(position)
                    parts[eye].textureSpots.append((view.project(position) ?? .zero) / view.size)
                    parts[eye].triangles.append(next)
                }
            }
        }
        return parts.filter { !$0.triangles.isEmpty }
    }

    private static func gains(_ picks: [Pick], count: Int) -> [Float] {
        var links: [SIMD2<Int32>: (sum: Float, count: Float)] = [:]
        for pick in picks {
            guard let eye = pick.eye, let other = pick.other, abs(pick.difference) < 0.7 else { continue }
            let isFirst = eye < other
            let key = isFirst ? SIMD2(Int32(eye), Int32(other)) : SIMD2(Int32(other), Int32(eye))
            let known = links[key] ?? (0, 0)
            links[key] = (known.sum + (isFirst ? pick.difference : -pick.difference), known.count + 1)
        }
        var neighbours = [[(other: Int, difference: Float, weight: Float)]](repeating: [], count: count)
        for (key, link) in links where link.count >= 10 {
            let first = Int(key.x), second = Int(key.y)
            let difference = link.sum / link.count
            let weight = min(link.count, 300)
            neighbours[first].append((second, -difference, weight))
            neighbours[second].append((first, difference, weight))
        }
        var levels = [Float](repeating: 0, count: count)
        for _ in 0..<100 {
            for index in levels.indices {
                var sum: Float = 0
                var weights: Float = 10
                for link in neighbours[index] {
                    sum += (levels[link.other] + link.difference) * link.weight
                    weights += link.weight
                }
                levels[index] = sum / weights
            }
        }
        return levels.map { exp(min(0.08, max(-0.5, $0))) }
    }

    private static func corners(_ mesh: LiveVolume.Mesh, _ at: Int) -> [SIMD3<Float>] {
        (0..<3).map { mesh.positions[Int(mesh.triangles[at + $0])] }
    }

    private static func cell(for maps: some Collection<DepthMap>) -> Float {
        var sure: [Float] = []
        for map in maps {
            for i in stride(from: 0, to: map.depths.count, by: 37) where map.isSure[i] { sure.append(map.depths[i]) }
        }
        guard !sure.isEmpty else { return cells.upperBound }
        sure.sort()
        let usual = sure[sure.count / 2] * 0.03, far = sure[sure.count * 9 / 10] * 0.015
        return min(cells.upperBound, max(cells.lowerBound, usual, far))
    }

    private static func picks(_ mesh: LiveVolume.Mesh, _ near: [Int], _ eyes: [Eye]) -> [Pick] {
        let spots = stride(from: 0, to: mesh.triangles.count, by: 3).map { corners(mesh, $0) }
        var totals: [Int: Float] = [:]
        let scored = spots.map { corners -> [Int: Float] in
            let own = scores(corners, near, eyes)
            for (eye, score) in own { totals[eye, default: 0] += score }
            return own
        }
        let order = totals.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
        return zip(spots, scored).map { corners, scores in
            guard let most = scores.values.max() else { return Pick() }
            let good: [Int] = Array(order.lazy.filter { (scores[$0] ?? 0) > most * 0.4 }.prefix(2))
            var pick = Pick(eye: good.first)
            let sum: SIMD3<Float> = corners[0] + corners[1] + corners[2]
            let middle = sum / 3
            if good.count == 2,
               let own = eyes[good[0]].map.brightness(at: middle),
               let theirs = eyes[good[1]].map.brightness(at: middle),
               min(own, theirs) > 8, max(own, theirs) < 245 {
                pick.other = good[1]
                pick.difference = log(own / theirs)
            }
            return pick
        }
    }

    private static func scores(_ corners: [SIMD3<Float>], _ near: [Int], _ eyes: [Eye]) -> [Int: Float] {
        let sum: SIMD3<Float> = corners[0] + corners[1] + corners[2]
        let middle = sum / 3
        let cross = simd_cross(corners[1] - corners[0], corners[2] - corners[0])
        let length = simd_length(cross)
        guard length > 1e-9 else { return [:] }
        let normal = cross / length
        var scores: [Int: Float] = [:]
        for index in near {
            let view = eyes[index].view
            guard corners.allSatisfy(view.sees), !eyes[index].map.hides(middle) else { continue }
            let offset = view.position - middle
            let distance = max(simd_length(offset), 0.3)
            let facing = abs(simd_dot(offset, normal)) / distance
            let score = (facing + 0.1) / distance
            scores[index] = eyes[index].map.mayHide(middle) ? score * 0.1 : score
        }
        return scores
    }

    private static func steady(_ meshes: [LiveVolume.Mesh]) -> [LiveVolume.Mesh] {
        var numbers: [SIMD3<Int32>: Int] = [:]
        var parents: [Int] = []
        func top(_ start: Int) -> Int {
            var at = start
            while parents[at] != at {
                parents[at] = parents[parents[at]]
                at = parents[at]
            }
            return at
        }
        var places: [[Int]] = []
        for mesh in meshes {
            var own: [Int] = []
            for position in mesh.positions {
                let key = SIMD3<Int32>((position * 1000).rounded(.toNearestOrAwayFromZero))
                let number = numbers[key] ?? parents.count
                if number == parents.count {
                    numbers[key] = number
                    parents.append(number)
                }
                own.append(number)
            }
            for at in stride(from: 0, to: mesh.triangles.count, by: 3) {
                let first = top(own[Int(mesh.triangles[at])])
                for other in 1...2 {
                    let second = top(own[Int(mesh.triangles[at + other])])
                    if second != first { parents[second] = first }
                }
            }
            places.append(own)
        }
        var counts = [Int](repeating: 0, count: parents.count)
        for (mesh, own) in zip(meshes, places) {
            for at in stride(from: 0, to: mesh.triangles.count, by: 3) {
                counts[top(own[Int(mesh.triangles[at])])] += 1
            }
        }
        return zip(meshes, places).map { mesh, own in
            var kept = mesh
            kept.triangles = []
            for at in stride(from: 0, to: mesh.triangles.count, by: 3)
            where counts[top(own[Int(mesh.triangles[at])])] >= smallestPiece {
                kept.triangles += mesh.triangles[at..<(at + 3)]
            }
            return kept
        }
    }
}
