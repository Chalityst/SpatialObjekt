import CoreGraphics
import Foundation
import simd

struct DepthMap {
    static let width = 160

    var view: Coverage.Photo
    var height: Int
    var depths: [Float]
    var isSure: [Bool]
    var light: [UInt8] = []

    func position(column: Int, row: Int) -> SIMD3<Float> {
        view.point(at: SIMD2(Float(column) + 0.5, Float(row) + 0.5), depth: depths[row * Self.width + column])
    }

    func mayHide(_ point: SIMD3<Float>) -> Bool {
        guard let pixel = view.project(point) else { return false }
        let column = Int(pixel.x), row = Int(pixel.y)
        guard column > 0, row > 0, column < Self.width - 1, row < height - 1 else { return false }
        let limit = simd_dot(point - view.position, view.forward) * 0.85
        var nearer = 0
        for y in (row - 1)...(row + 1) {
            for x in (column - 1)...(column + 1) where depths[y * Self.width + x] < limit { nearer += 1 }
        }
        return nearer >= 7
    }

    func agreeing(with points: [SIMD3<Float>]) -> DepthMap {
        var shares: [Float] = []
        for point in points {
            guard let pixel = view.project(point), pixel.x >= 0, pixel.y >= 0,
                  pixel.x < Float(Self.width), pixel.y < Float(height) else { continue }
            let own = simd_dot(point - view.position, view.forward)
            let i = Int(pixel.y) * Self.width + Int(pixel.x)
            guard own < PhotoDepth.trusted, isSure[i] else { continue }
            shares.append(depths[i] / own)
        }
        guard shares.count >= 8 else { return self }
        let middle = shares.sorted()[shares.count / 2]
        guard middle > 1.2 || middle < 0.7 else { return self }
        var map = self
        map.isSure = [Bool](repeating: false, count: isSure.count)
        return map
    }

    func brightness(at point: SIMD3<Float>) -> Float? {
        guard !light.isEmpty, let pixel = view.project(point) else { return nil }
        let column = Int(pixel.x), row = Int(pixel.y)
        guard column > 0, row > 0, column < Self.width - 1, row < height - 1 else { return nil }
        var sum = 0
        for y in (row - 1)...(row + 1) {
            for x in (column - 1)...(column + 1) { sum += Int(light[y * Self.width + x]) }
        }
        return Float(sum) / 9
    }

    func sureDepth(at spot: SIMD2<Float>, reach: Int = 2, needed: Int = 5) -> Float? {
        let column = Int(spot.x * Float(Self.width)), row = Int(spot.y * Float(height))
        var found: [Float] = []
        for y in max(0, row - reach)...max(0, min(height - 1, row + reach)) {
            for x in max(0, column - reach)...max(0, min(Self.width - 1, column + reach))
            where isSure[y * Self.width + x] {
                found.append(depths[y * Self.width + x])
            }
        }
        return found.count >= needed ? found.sorted()[found.count / 2] : nil
    }

    func hides(_ point: SIMD3<Float>) -> Bool {
        guard let pixel = view.project(point) else { return false }
        let spot = pixel / view.size
        guard spot.x >= 0, spot.y >= 0, spot.x < 1, spot.y < 1,
              let depth = sureDepth(at: spot, reach: 1, needed: 3) else { return false }
        return depth < simd_dot(point - view.position, view.forward) * 0.88
    }
}

enum PhotoDepth {
    static let mostPhotos = 160
    private static let steps = 64
    private static let nearest: Float = 0.4
    private static let farthest: Float = 100
    static let trusted: Float = 10

    struct Picture {
        var view: Coverage.Photo
        var height: Int
        var pixels: [Float]
        var light: [UInt8] = []
    }

    static func withoutJumps(_ frames: [ScanFile.Frame]) -> [ScanFile.Frame] {
        let ordered = frames.sorted { $0.time < $1.time }
        let places = ordered.map { simd_float4x4(values: $0.transform)?.position ?? .zero }
        guard ordered.count > 10 else { return frames }
        let steps = (1..<ordered.count).map { index -> (length: Float, speed: Float) in
            let length = simd_distance(places[index], places[index - 1])
            return (length, length / Float(max(ordered[index].time - ordered[index - 1].time, 0.05)))
        }
        var runs: [[ScanFile.Frame]] = [[ordered[0]]]
        for index in steps.indices {
            let around = steps[max(0, index - 5)...min(steps.count - 1, index + 5)].map(\.speed).sorted()
            let usual = around[around.count / 2]
            let isJump = steps[index].length > 1.5 && steps[index].speed > max(2, usual * 4)
            if isJump { runs.append([]) }
            runs[runs.count - 1].append(ordered[index + 1])
        }
        guard runs.count > 1 else { return frames }
        return runs.max { $0.count < $1.count } ?? frames
    }

    static func spread(_ frames: [ScanFile.Frame]) -> [ScanFile.Frame] {
        var chosen: [(frame: ScanFile.Frame, pose: simd_float4x4)] = []
        for frame in frames {
            guard let pose = simd_float4x4(values: frame.transform) else { continue }
            let isNew = chosen.allSatisfy {
                simd_distance($0.pose.position, pose.position) > 0.25
                    || CaptureGate.angle(from: $0.pose, to: pose) > 0.2
            }
            if isNew { chosen.append((frame, pose)) }
        }
        let count = min(chosen.count, mostPhotos)
        return (0..<count).map { chosen[$0 * chosen.count / count].frame }
    }

    static func maps(folder: URL, frames: [ScanFile.Frame], for chosen: [ScanFile.Frame]) -> [String: DepthMap] {
        let views = frames.compactMap { frame in
            simd_float4x4(values: frame.transform).map { (file: frame.file, view: small(frame, $0)) }
        }
        let byFile = Dictionary(views.map { ($0.file, $0.view) }) { first, _ in first }
        var jobs: [(file: String, sources: [String])] = []
        for frame in chosen {
            guard let view = byFile[frame.file] else { continue }
            let others = views.filter { $0.file != frame.file }
            let sources = sources(for: view, from: others.map(\.view))
            if !sources.isEmpty { jobs.append((frame.file, sources.map { others[$0].file })) }
        }

        let files = Array(Set(jobs.flatMap { [$0.file] + $0.sources }))
        let loaded = parallel(files.count) { index in
            byFile[files[index]].flatMap { picture(folder.appending(path: "images/\(files[index])"), $0) }
        }
        var pictures: [String: Picture] = [:]
        for (file, picture) in zip(files, loaded) { pictures[file] = picture }

        let measured = parallel(jobs.count) { index -> DepthMap? in
            let job = jobs[index]
            let sources = job.sources.compactMap { pictures[$0] }
            guard let picture = pictures[job.file], !sources.isEmpty else { return nil }
            return measure(picture, sources)
        }
        let checked = parallel(jobs.count) { index in
            measured[index].map { map in
                check(map, against: measured.enumerated().compactMap { $0.offset == index ? nil : $0.element })
            }
        }
        var maps: [String: DepthMap] = [:]
        for (job, map) in zip(jobs, checked) { maps[job.file] = map }
        return maps
    }

    static func sources(for view: Coverage.Photo, from others: [Coverage.Photo]) -> [Int] {
        let ranked = others.enumerated().compactMap { index, other -> (index: Int, rank: Float)? in
            let distance = simd_distance(other.position, view.position)
            guard distance > 0.06, distance < 1.5, simd_dot(other.forward, view.forward) > 0.85 else { return nil }
            return (index, abs(distance - 0.25))
        }
        return ranked.sorted { $0.rank < $1.rank }.prefix(4).map(\.index)
    }

    static func points(_ maps: [String: DepthMap]) -> [SIMD3<Float>] {
        maps.sorted { $0.key < $1.key }.flatMap { _, map in
            stride(from: 2, to: map.height, by: 4).flatMap { row in
                stride(from: 2, to: DepthMap.width, by: 4).compactMap { column in
                    map.isSure[row * DepthMap.width + column] ? map.position(column: column, row: row) : nil
                }
            }
        }
    }

    static func parallel<T>(_ count: Int, _ work: (Int) -> T?) -> [T?] {
        var results = [T?](repeating: nil, count: count)
        results.withUnsafeMutableBufferPointer { buffer in
            let buffer = UncheckedBuffer(pointer: buffer)
            DispatchQueue.concurrentPerform(iterations: count) { buffer.pointer[$0] = work($0) }
        }
        return results
    }

    private struct UncheckedBuffer<T>: @unchecked Sendable {
        let pointer: UnsafeMutableBufferPointer<T>
    }

    static func small(_ frame: ScanFile.Frame, _ pose: simd_float4x4) -> Coverage.Photo {
        var view = Coverage.Photo(frame, pose: pose)
        let scale = Float(DepthMap.width) / view.size.x
        view.focal *= scale
        view.center *= scale
        view.size = [Float(DepthMap.width), (view.size.y * scale).rounded()]
        return view
    }

    private static func picture(_ url: URL, _ view: Coverage.Photo) -> Picture? {
        PlanePainter.shrunk(url, side: DepthMap.width * 2).flatMap { picture($0, view) }
    }

    static func picture(_ image: CGImage, _ view: Coverage.Photo) -> Picture? {
        let width = DepthMap.width, height = Int(view.size.y)
        var bytes = [UInt8](repeating: 0, count: width * height)
        let isDrawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width,
                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard isDrawn else { return nil }
        let grey = bytes.map(Float.init)
        let mean = blurred(grey, width, height, 3)
        let square = blurred(grey.map { $0 * $0 }, width, height, 3)
        let pixels = grey.indices.map { i in
            (grey[i] - mean[i]) / (max(square[i] - mean[i] * mean[i], 0).squareRoot() + 4)
        }
        return Picture(view: view, height: height, pixels: pixels, light: bytes)
    }

    private static func blurred(_ input: [Float], _ width: Int, _ height: Int, _ reach: Int) -> [Float] {
        var rows = input
        var output = input
        let share = 1 / Float(2 * reach + 1)
        for y in 0..<height {
            for x in 0..<width {
                var sum: Float = 0
                for d in -reach...reach { sum += input[y * width + min(width - 1, max(0, x + d))] }
                rows[y * width + x] = sum * share
            }
        }
        for y in 0..<height {
            for x in 0..<width {
                var sum: Float = 0
                for d in -reach...reach { sum += rows[min(height - 1, max(0, y + d)) * width + x] }
                output[y * width + x] = sum * share
            }
        }
        return output
    }

    private static func inverseDepth(_ step: Float) -> Float {
        1 / farthest + (1 / nearest - 1 / farthest) * step / Float(steps - 1)
    }

    static func measure(_ picture: Picture, _ sources: [Picture]) -> DepthMap {
        let width = DepthMap.width, height = picture.height, count = width * height
        var costs = [Float](repeating: 0, count: count * steps)
        let rays = (0..<count).map { i in
            picture.view.ray(at: SIMD2(Float(i % width) + 0.5, Float(i / width) + 0.5))
        }
        for step in 0..<steps {
            let share = inverseDepth(Float(step))
            let matches = sources.map { source -> [Float] in
                let matrix = source.view.worldToCamera
                let start = matrix * SIMD4(picture.view.position, 1) * share
                let focal = source.view.focal, center = source.view.center
                var difference = [Float](repeating: 1, count: count)
                source.pixels.withUnsafeBufferPointer { pixels in
                    for i in 0..<count {
                        let spot = matrix * SIMD4(rays[i], 0) + start
                        guard spot.z < 0 else { continue }
                        let x = -spot.x / spot.z * focal.x + center.x - 0.5
                        let y = spot.y / spot.z * focal.y + center.y - 0.5
                        guard x >= 0, y >= 0, x < Float(width - 1), y < Float(source.height - 1) else { continue }
                        let left = Int(x), top = Int(y)
                        let right = x - Float(left), down = y - Float(top)
                        let at = top * width + left
                        let above = pixels[at] * (1 - right) + pixels[at + 1] * right
                        let below = pixels[at + width] * (1 - right) + pixels[at + width + 1] * right
                        difference[i] = min(abs(above * (1 - down) + below * down - picture.pixels[i]), 1.5)
                    }
                }
                return blurred(difference, width, height, 1)
            }
            let used = (matches.count + 1) / 2
            for i in 0..<count {
                var best = SIMD4<Float>(repeating: .infinity)
                for (k, match) in matches.enumerated() { best[k] = match[i] }
                var sum: Float = 0
                for _ in 0..<used {
                    let least = best.min()
                    sum += least
                    for k in 0..<4 where best[k] == least {
                        best[k] = .infinity
                        break
                    }
                }
                costs[i * steps + step] = sum / Float(used)
            }
        }
        let total = smoothed(costs, width, height)
        let depths = (0..<count).map { i -> Float in
            let row = total[(i * steps)..<((i + 1) * steps)]
            let best = row.indices.min { row[$0] < row[$1] }! - i * steps
            let k = min(steps - 2, max(1, best)), at = i * steps + k
            let before = total[at - 1], middle = total[at], after = total[at + 1]
            let shift = (before - after) / max(2 * (before - 2 * middle + after), 1e-6)
            return 1 / inverseDepth(Float(k) + min(0.5, max(-0.5, shift)))
        }
        return DepthMap(
            view: picture.view, height: height, depths: depths, isSure: [Bool](repeating: false, count: count),
            light: picture.light)
    }

    private static func smoothed(_ costs: [Float], _ width: Int, _ height: Int) -> [Float] {
        let small: Float = 0.1, large: Float = 0.8
        var total = [Float](repeating: 0, count: costs.count)
        var last = [Float](repeating: 0, count: steps)
        var next = last
        var lines: [(start: Int, step: Int, count: Int)] = []
        for row in 0..<height {
            lines.append((start: row * width, step: 1, count: width))
            lines.append((start: row * width + width - 1, step: -1, count: width))
        }
        for column in 0..<width {
            lines.append((start: column, step: width, count: height))
            lines.append((start: (height - 1) * width + column, step: -width, count: height))
        }
        for line in lines {
            for n in 0..<line.count {
                let at = (line.start + n * line.step) * steps
                if n == 0 {
                    for k in 0..<steps { next[k] = costs[at + k] }
                } else {
                    let least = last.min()!
                    for k in 0..<steps {
                        var best = min(last[k], least + large)
                        if k > 0 { best = min(best, last[k - 1] + small) }
                        if k < steps - 1 { best = min(best, last[k + 1] + small) }
                        next[k] = costs[at + k] + best - least
                    }
                }
                for k in 0..<steps { total[at + k] += next[k] }
                swap(&last, &next)
            }
        }
        return total
    }

    static func check(_ map: DepthMap, against others: [DepthMap]) -> DepthMap {
        var map = map
        let near = others.filter {
            simd_distance($0.view.position, map.view.position) < 3
                && simd_dot($0.view.forward, map.view.forward) > 0.3
        }
        for row in 0..<map.height {
            for column in 0..<DepthMap.width {
                guard map.depths[row * DepthMap.width + column] < trusted else { continue }
                let point = map.position(column: column, row: row)
                map.isSure[row * DepthMap.width + column] = near.contains { other in
                    guard let pixel = other.view.project(point), pixel.x >= 0, pixel.y >= 0,
                          pixel.x < Float(DepthMap.width), pixel.y < Float(other.height) else { return false }
                    let depth = simd_dot(point - other.view.position, other.view.forward)
                    return abs(other.depths[Int(pixel.y) * DepthMap.width + Int(pixel.x)] / depth - 1) < 0.05
                }
            }
        }
        return map
    }
}
