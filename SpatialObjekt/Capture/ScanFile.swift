import ARKit
import simd

/// The contents of `scan.json`. The PC tool in `pc/spatialobjekt/scan.py` reads the same fields,
/// so raise `currentVersion` in both when they change.
struct ScanFile: Codable, Equatable {
    static let currentVersion = 1

    struct Frame: Codable, Equatable {
        var file: String
        var width: Int
        var height: Int
        var fx: Float
        var fy: Float
        var cx: Float
        var cy: Float
        var time: Double
        /// Camera-to-world, column by column, in ARKit axes and metres.
        var transform: [Float]
    }

    struct Plane: Codable, Equatable {
        var alignment: String
        var classification: String
        /// Metres along the plane's own X and Z axes.
        var width: Float
        var length: Float
        /// Plane-to-world. The plane is centred on its origin, with its normal along +Y.
        var transform: [Float]
    }

    var version = currentVersion
    var name: String
    var device: String
    var frames: [Frame] = []
    var planes: [Plane] = []
}

extension ScanFile.Frame {
    init(file: String, camera: ARCamera, time: Double) {
        let k = camera.intrinsics
        self.init(
            file: file,
            width: Int(camera.imageResolution.width),
            height: Int(camera.imageResolution.height),
            fx: k[0][0], fy: k[1][1], cx: k[2][0], cy: k[2][1],
            time: time,
            transform: camera.transform.values
        )
    }
}

extension ScanFile.Plane {
    init(anchor: ARPlaneAnchor) {
        let extent = anchor.planeExtent
        self.init(
            alignment: anchor.alignment == .horizontal ? "horizontal" : "vertical",
            classification: anchor.classification.name,
            width: extent.width,
            length: extent.height,
            transform: Self.placement(
                anchor: anchor.transform, center: anchor.center, rotation: extent.rotationOnYAxis
            ).values
        )
    }

    /// An anchor's plane is offset and turned inside the anchor; this folds both into one matrix.
    static func placement(anchor: simd_float4x4, center: SIMD3<Float>, rotation: Float) -> simd_float4x4 {
        var local = simd_float4x4(simd_quatf(angle: rotation, axis: [0, 1, 0]))
        local.columns.3 = SIMD4(center, 1)
        return anchor * local
    }
}

extension ARPlaneAnchor.Classification {
    var name: String {
        switch self {
        case .wall: "wall"
        case .floor: "floor"
        case .ceiling: "ceiling"
        case .table: "table"
        case .seat: "seat"
        case .window: "window"
        case .door: "door"
        default: "surface"
        }
    }
}

extension simd_float4x4 {
    /// Reads what `values` wrote. Gives nothing if the list is damaged.
    init?(values: [Float]) {
        guard values.count == 16, values.allSatisfy(\.isFinite) else { return nil }
        func column(_ i: Int) -> SIMD4<Float> { SIMD4(values[i], values[i + 1], values[i + 2], values[i + 3]) }
        self.init(column(0), column(4), column(8), column(12))
    }

    var values: [Float] {
        [columns.0, columns.1, columns.2, columns.3].flatMap { [$0.x, $0.y, $0.z, $0.w] }
    }

    var position: SIMD3<Float> { SIMD3(columns.3.x, columns.3.y, columns.3.z) }

    /// The direction an ARKit camera with this pose looks in.
    var forward: SIMD3<Float> { -SIMD3(columns.2.x, columns.2.y, columns.2.z) }

    // ARKit's camera axes follow the sensor, which is sideways when the phone is upright.
    var portraitRight: SIMD3<Float> { SIMD3(columns.1.x, columns.1.y, columns.1.z) }
    var portraitUp: SIMD3<Float> { -SIMD3(columns.0.x, columns.0.y, columns.0.z) }
}
