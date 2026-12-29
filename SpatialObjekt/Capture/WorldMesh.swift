import Foundation
import simd

struct WorldMesh {
    struct Part {
        var file: String
        var positions: [SIMD3<Float>] = []
        var textureSpots: [SIMD2<Float>] = []
        var triangles: [Int32] = []
    }

    private static let cell: Float = 0.08
    private static let smallestPiece = 60

    private struct Eye {
        var file: String
        var view: Coverage.Photo
        var map: DepthMap
    }

    static func make(maps: [String: DepthMap], frames: [ScanFile.Frame], planes: [ScanFile.Plane]) -> [Part] {
        var volume = LiveVolume(cell: cell, farthest: PhotoDepth.trusted, seenEnough: 1)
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
        let chosen = PhotoDepth.parallel(pieces.count) { index -> [Int]? in
            let mesh = pieces[index]
            guard let first = mesh.positions.first else { return nil }
            let near = eyes.indices.filter {
                simd_distance(eyes[$0].view.position, first) < PhotoDepth.trusted + size * 2
            }
            return stride(from: 0, to: mesh.triangles.count, by: 3).map { at in
                best(corners(mesh, at), near, eyes) ?? -1
            }
        }

        var parts = eyes.map { Part(file: $0.file) }
        for (mesh, picks) in zip(pieces, chosen) {
            guard let picks else { continue }
            var added: [SIMD2<Int32>: Int32] = [:]
            for (triangle, eye) in picks.enumerated() where eye >= 0 {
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

    private static func corners(_ mesh: LiveVolume.Mesh, _ at: Int) -> [SIMD3<Float>] {
        (0..<3).map { mesh.positions[Int(mesh.triangles[at + $0])] }
    }

    private static func best(_ corners: [SIMD3<Float>], _ near: [Int], _ eyes: [Eye]) -> Int? {
        let sum: SIMD3<Float> = corners[0] + corners[1] + corners[2]
        let middle = sum / 3
        let cross = simd_cross(corners[1] - corners[0], corners[2] - corners[0])
        let length = simd_length(cross)
        guard length > 1e-9 else { return nil }
        let normal = cross / length
        var best: Int?
        var most: Float = 0
        for index in near {
            let view = eyes[index].view
            let offset = view.position - middle
            let distance = max(simd_length(offset), 0.3)
            let facing = abs(simd_dot(offset, normal)) / distance
            let score = (facing + 0.1) / distance
            guard score > most, corners.allSatisfy(view.sees), !eyes[index].map.hides(middle) else { continue }
            most = score
            best = index
        }
        return best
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
