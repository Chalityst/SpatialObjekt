import CoreImage
import simd
import UIKit

/// Saves camera frames as JPEGs on a background queue.
final class PhotoWriter {
    private let queue = DispatchQueue(label: "PhotoWriter", qos: .userInitiated)
    private let context = CIContext()
    private(set) var pending = 0

    /// ARKit stops delivering frames if too many of its buffers are held at once.
    var isBusy: Bool { pending >= 2 }

    /// Call on the main thread. `completion` runs on the main thread, with a small upright preview.
    func write(_ buffer: CVPixelBuffer, to url: URL, completion: @escaping (Result<UIImage, Error>) -> Void) {
        pending += 1
        queue.async { [context] in
            let image = CIImage(cvPixelBuffer: buffer)
            let result = Result {
                try context.writeJPEGRepresentation(
                    of: image, to: url, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!,
                    options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.92]
                )
                let scale = 160 / image.extent.width
                let small = image.transformed(by: .init(scaleX: scale, y: scale))
                guard let preview = context.createCGImage(small, from: small.extent) else {
                    throw CocoaError(.fileWriteUnknown)
                }
                // The sensor is sideways when the phone is upright.
                return UIImage(cgImage: preview, scale: 1, orientation: .right)
            }
            DispatchQueue.main.async {
                self.pending -= 1
                completion(result)
            }
        }
    }

    /// Runs `body` on the main thread once every photo so far is saved.
    func whenIdle(_ body: @escaping () -> Void) {
        queue.async { DispatchQueue.main.async(execute: body) }
    }

    /// Reads colours straight out of ARKit's YCbCr buffer.
    static func colors(at pixels: [SIMD2<Int>], in buffer: CVPixelBuffer) -> [SIMD3<Float>] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPlaneCount(buffer) == 2,
              let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self),
              let chroma = CVPixelBufferGetBaseAddressOfPlane(buffer, 1)?.assumingMemoryBound(to: UInt8.self)
        else { return pixels.map { _ in .one } }
        let lumaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)
        let chromaRow = CVPixelBufferGetBytesPerRowOfPlane(buffer, 1)
        return pixels.map { pixel in
            let y = Float(luma[pixel.y * lumaRow + pixel.x])
            let c = pixel.y / 2 * chromaRow + pixel.x / 2 * 2
            let cb = Float(chroma[c]) - 128
            let cr = Float(chroma[c + 1]) - 128
            let rgb = SIMD3(y + 1.402 * cr, y - 0.344 * cb - 0.714 * cr, y + 1.772 * cb) / 255
            return simd_clamp(rgb, .zero, .one)
        }
    }
}
