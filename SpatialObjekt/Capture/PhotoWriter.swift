import CoreImage
import simd
import UIKit

final class PhotoWriter {
    private let queue = DispatchQueue(label: "PhotoWriter", qos: .userInitiated)
    private let context = CIContext()
    private(set) var pending = 0

    var isBusy: Bool { pending >= 2 }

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
                return UIImage(cgImage: preview, scale: 1, orientation: .right)
            }
            DispatchQueue.main.async {
                self.pending -= 1
                completion(result)
            }
        }
    }

    func perform(_ work: @escaping () throws -> Void, completion: @escaping (Result<Void, Error>) -> Void) {
        queue.async {
            let result = Result(catching: work)
            DispatchQueue.main.async { completion(result) }
        }
    }

    func whenIdle(_ body: @escaping () -> Void) {
        queue.async { DispatchQueue.main.async(execute: body) }
    }

    static func detail(of buffer: CVPixelBuffer) -> Float {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard CVPixelBufferGetPlaneCount(buffer) == 2,
              let luma = CVPixelBufferGetBaseAddressOfPlane(buffer, 0)?.assumingMemoryBound(to: UInt8.self)
        else { return 1 }
        return detail(
            luma, width: CVPixelBufferGetWidthOfPlane(buffer, 0), height: CVPixelBufferGetHeightOfPlane(buffer, 0),
            row: CVPixelBufferGetBytesPerRowOfPlane(buffer, 0))
    }

    static func detail(_ luma: UnsafePointer<UInt8>, width: Int, height: Int, row: Int) -> Float {
        var sum = 0, light = 0, count = 0
        for y in stride(from: 0, to: height - 2, by: 12) {
            for x in stride(from: 0, to: width - 2, by: 12) {
                let at = y * row + x
                let here = Int(luma[at])
                let across = Int(luma[at + 2]) - here
                let down = Int(luma[at + 2 * row]) - here
                sum += across * across + down * down
                light += here
                count += 1
            }
        }
        guard count > 0, light > 0 else { return 0 }
        let mean = Float(light) / Float(count)
        return Float(sum) / Float(count) / (mean * mean)
    }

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
