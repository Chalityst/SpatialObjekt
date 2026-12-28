import CoreGraphics
import ImageIO
import simd
import UIKit

final class PlanePainter {
    private struct Photo {
        var frame: ScanFile.Frame
        var view: Coverage.Photo
    }

    private struct Blocker {
        var toPlane: simd_float4x4
        var half: SIMD2<Float>

        func hides(_ point: SIMD3<Float>, from eye: SIMD3<Float>) -> Bool {
            let a = toPlane * SIMD4(eye, 1)
            let b = toPlane * SIMD4(point, 1)
            guard a.y * b.y < 0, abs(b.y) > 0.05 else { return false }
            let hit = a + (b - a) * (a.y / (a.y - b.y))
            return abs(hit.x) < half.x && abs(hit.z) < half.y
        }
    }

    private final class Pixels {
        let width: Int
        let height: Int
        let bytes: [UInt8]

        init?(_ image: CGImage) {
            let width = image.width, height = image.height
            var bytes = [UInt8](repeating: 0, count: width * height * 4)
            let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
                guard let context = PlanePainter.context(buffer.baseAddress, width: width, height: height) else {
                    return false
                }
                context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
                return true
            }
            guard drawn else { return nil }
            self.width = width
            self.height = height
            self.bytes = bytes
        }
    }

    private static let texelsPerMetre: Float = 110
    private static let largestSide = 768
    private static let tile = 16

    private let folder: URL
    private let photos: [Photo]
    private let furniture: [Blocker]
    private let maps: [String: DepthMap]
    private let cache = NSCache<NSString, Pixels>()

    init(folder: URL, frames: [ScanFile.Frame], planes: [ScanFile.Plane], maps: [String: DepthMap] = [:]) {
        self.folder = folder
        self.maps = maps
        furniture = planes.compactMap { plane in
            guard plane.alignment == "horizontal", !["floor", "ceiling"].contains(plane.classification),
                  let transform = simd_float4x4(values: plane.transform) else { return nil }
            return Blocker(toPlane: transform.inverse, half: [plane.width / 2, plane.length / 2])
        }
        photos = frames.compactMap { frame in
            simd_float4x4(values: frame.transform).map { Photo(frame: frame, view: Coverage.Photo(frame, pose: $0)) }
        }
        cache.countLimit = 100
    }

    func paint(_ plane: ScanFile.Plane) -> CGImage? {
        guard let transform = simd_float4x4(values: plane.transform), plane.width > 0, plane.length > 0 else {
            return nil
        }
        let scale = min(Self.texelsPerMetre, Float(Self.largestSide) / max(plane.width, plane.length))
        let width = max(1, Int(plane.width * scale))
        let height = max(1, Int(plane.length * scale))
        func world(_ x: Int, _ y: Int) -> SIMD3<Float> {
            let local = SIMD4<Float>(
                (Float(x) + 0.5) / Float(width) * plane.width - plane.width / 2, 0,
                (Float(y) + 0.5) / Float(height) * plane.length - plane.length / 2, 1)
            let point = transform * local
            return SIMD3(point.x, point.y, point.z)
        }
        let normal = simd_normalize(SIMD3(transform.columns.1.x, transform.columns.1.y, transform.columns.1.z))

        var tiles: [Int: [(x: Int, y: Int, rank: UInt8)]] = [:]
        for y in stride(from: 0, to: height, by: Self.tile) {
            for x in stride(from: 0, to: width, by: Self.tile) {
                let right = min(width, x + Self.tile) - 1, bottom = min(height, y + Self.tile) - 1
                let spots = [
                    world((x + right) / 2, (y + bottom) / 2),
                    world(x, y), world(right, y), world(x, bottom), world(right, bottom),
                ]
                for (rank, photo) in bestPhotos(for: spots, normal: normal).enumerated() {
                    tiles[photo, default: []].append((x, y, UInt8(rank)))
                }
            }
        }

        var output = [UInt8](repeating: 0, count: width * height * 4)
        var ranks = [UInt8](repeating: .max, count: width * height)
        let order = tiles.sorted { a, b in
            a.value.lazy.filter { $0.rank == 0 }.count > b.value.lazy.filter { $0.rank == 0 }.count
        }
        for (index, corners) in order {
            let photo = photos[index]
            let isNeeded = corners.contains { corner in
                (corner.y..<min(height, corner.y + Self.tile)).contains { y in
                    ranks[(y * width + corner.x)..<(y * width + min(width, corner.x + Self.tile))]
                        .contains { $0 > corner.rank }
                }
            }
            guard isNeeded, let pixels = pixels(of: photo.frame) else { continue }
            let shrink = SIMD2(Float(pixels.width), Float(pixels.height)) / photo.view.size
            for corner in corners {
                for y in corner.y..<min(height, corner.y + Self.tile) {
                    for x in corner.x..<min(width, corner.x + Self.tile) {
                        guard corner.rank < ranks[y * width + x],
                              let spot = photo.view.project(world(x, y)) else { continue }
                        let column = Int(spot.x * shrink.x), row = Int(spot.y * shrink.y)
                        guard column >= 0, row >= 0, column < pixels.width, row < pixels.height else { continue }
                        let from = (row * pixels.width + column) * 4
                        let to = (y * width + x) * 4
                        for channel in 0..<3 { output[to + channel] = pixels.bytes[from + channel] }
                        output[to + 3] = 255
                        ranks[y * width + x] = corner.rank
                    }
                }
            }
        }
        return output.withUnsafeMutableBytes {
            Self.context($0.baseAddress, width: width, height: height)?.makeImage()
        }
    }

    private func bestPhotos(for spots: [SIMD3<Float>], normal: SIMD3<Float>) -> [Int] {
        var found: [(index: Int, score: Float)] = []
        for (index, photo) in photos.enumerated() {
            let offset = photo.view.position - spots[0]
            let distance = max(simd_length(offset), 0.1)
            let facing = abs(simd_dot(offset, normal)) / distance
            guard facing > 0.17 else { continue }
            let seen = spots.filter(photo.view.sees).count
            guard seen > 0, !furniture.contains(where: { blocker in
                spots.contains { blocker.hides($0, from: photo.view.position) }
            }) else { continue }
            if let map = maps[photo.frame.file], spots.filter(map.hides).count > 1 { continue }
            found.append((index, facing / distance + (seen == spots.count ? 100 : 0)))
        }
        return found.sorted { $0.score > $1.score }.prefix(6).map(\.index)
    }

    private func pixels(of frame: ScanFile.Frame) -> Pixels? {
        if let cached = cache.object(forKey: frame.file as NSString) { return cached }
        guard let image = Self.shrunk(folder.appending(path: "images/\(frame.file)"), side: 480),
              let pixels = Pixels(image) else { return nil }
        cache.setObject(pixels, forKey: frame.file as NSString)
        return pixels
    }

    static func shrunk(_ url: URL, side: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ] as CFDictionary)
    }

    private static func context(_ data: UnsafeMutableRawPointer?, width: Int, height: Int) -> CGContext? {
        CGContext(
            data: data, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    }
}
