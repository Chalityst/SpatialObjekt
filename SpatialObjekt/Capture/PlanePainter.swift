import CoreGraphics
import ImageIO
import simd
import UIKit

/// Colours a flat surface from the photos that saw it, for the preview.
///
/// Each small tile takes its colours from the photo with the closest, straightest view. It can't
/// tell when something stood in front of the surface, so furniture ends up painted on walls.
/// The PC tool, which measures depth, doesn't have that problem.
final class PlanePainter {
    private struct Photo {
        var frame: ScanFile.Frame
        var view: Coverage.Photo
    }

    /// A photo's pixels, four bytes each.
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
    private let cache = NSCache<NSString, Pixels>()

    init(folder: URL, frames: [ScanFile.Frame]) {
        self.folder = folder
        photos = frames.compactMap { frame in
            simd_float4x4(values: frame.transform).map { Photo(frame: frame, view: Coverage.Photo(frame, pose: $0)) }
        }
        cache.countLimit = 24
    }

    /// The top row of the picture is the plane's -Z edge. Parts that no photo saw stay clear.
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

        // Group the tiles by photo, so that each photo is only opened once.
        var tiles: [Int: [(x: Int, y: Int)]] = [:]
        for y in stride(from: 0, to: height, by: Self.tile) {
            for x in stride(from: 0, to: width, by: Self.tile) {
                let middle = world(min(width - 1, x + Self.tile / 2), min(height - 1, y + Self.tile / 2))
                if let best = bestPhoto(for: middle, normal: normal) { tiles[best, default: []].append((x, y)) }
            }
        }

        var output = [UInt8](repeating: 0, count: width * height * 4)
        for (index, corners) in tiles {
            let photo = photos[index]
            guard let pixels = pixels(of: photo.frame) else { continue }
            let shrink = SIMD2(Float(pixels.width), Float(pixels.height)) / photo.view.size
            for corner in corners {
                for y in corner.y..<min(height, corner.y + Self.tile) {
                    for x in corner.x..<min(width, corner.x + Self.tile) {
                        guard let spot = photo.view.project(world(x, y)) else { continue }
                        let column = Int(spot.x * shrink.x), row = Int(spot.y * shrink.y)
                        guard column >= 0, row >= 0, column < pixels.width, row < pixels.height else { continue }
                        let from = (row * pixels.width + column) * 4
                        let to = (y * width + x) * 4
                        for channel in 0..<3 { output[to + channel] = pixels.bytes[from + channel] }
                        output[to + 3] = 255
                    }
                }
            }
        }
        return output.withUnsafeMutableBytes {
            Self.context($0.baseAddress, width: width, height: height)?.makeImage()
        }
    }

    private func bestPhoto(for point: SIMD3<Float>, normal: SIMD3<Float>) -> Int? {
        var best: (index: Int, score: Float)?
        for (index, photo) in photos.enumerated() where photo.view.sees(point) {
            let offset = photo.view.position - point
            let distance = max(simd_length(offset), 0.1)
            let facing = abs(simd_dot(offset, normal)) / distance
            // Below about 10 degrees a photo only smears.
            guard facing > 0.17 else { continue }
            let score = facing / distance
            if score > best?.score ?? 0 { best = (index, score) }
        }
        return best?.index
    }

    private func pixels(of frame: ScanFile.Frame) -> Pixels? {
        if let cached = cache.object(forKey: frame.file as NSString) { return cached }
        guard let image = Self.shrunk(folder.appending(path: "images/\(frame.file)"), side: 960),
              let pixels = Pixels(image) else { return nil }
        cache.setObject(pixels, forKey: frame.file as NSString)
        return pixels
    }

    /// Opens a photo no larger than needed, which is much faster than decoding all of it.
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
