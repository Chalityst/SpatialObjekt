import Foundation

/// Reads and writes the tracked points as `points.ply`, a format most 3D programs open.
enum PointFile {
    static let name = "points.ply"
    private static let stride = 15  // three floats and three colour bytes

    static func encode(_ points: [MapPoint]) -> Data {
        var data = Data("""
            ply
            format binary_little_endian 1.0
            element vertex \(points.count)
            property float x
            property float y
            property float z
            property uchar red
            property uchar green
            property uchar blue
            end_header

            """.utf8)
        data.reserveCapacity(data.count + points.count * stride)
        for point in points {
            for value in [point.position.x, point.position.y, point.position.z] {
                withUnsafeBytes(of: value.bitPattern.littleEndian) { data.append(contentsOf: $0) }
            }
            for value in [point.color.x, point.color.y, point.color.z] {
                data.append(UInt8(min(255, max(0, value * 255)).rounded()))
            }
        }
        return data
    }

    /// Reads files written by `encode`. Anything else gives no points.
    static func decode(_ data: Data) -> [MapPoint] {
        guard let header = data.range(of: Data("end_header\n".utf8)) else { return [] }
        let bytes = [UInt8](data[header.upperBound...])
        func float(at index: Int) -> Float {
            Float(bitPattern: (0..<4).reduce(0) { $0 | UInt32(bytes[index + $1]) << (8 * UInt32($1)) })
        }
        return (0..<bytes.count / stride).map { row in
            let start = row * stride
            return MapPoint(
                position: [float(at: start), float(at: start + 4), float(at: start + 8)],
                color: SIMD3(Float(bytes[start + 12]), Float(bytes[start + 13]), Float(bytes[start + 14])) / 255)
        }
    }
}
