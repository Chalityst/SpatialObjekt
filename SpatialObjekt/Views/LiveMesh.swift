import SceneKit
import UIKit

final class LiveMesh {
    private static let pause: TimeInterval = 0.8
    private static let pushBack = """
        float3 eye = (scn_node.inverseModelViewTransform * float4(0, 0, 0, 1)).xyz;
        _geometry.position.xyz = eye + (_geometry.position.xyz - eye) * 1.015;
        """
    private static let tintDistance: Float = 20
    private static let blue = SIMD3<Float>(0.12, 0.22, 0.9)

    let pieces = SCNNode()
    let tint = SCNNode()

    private let queue = DispatchQueue(label: "LiveMesh", qos: .userInitiated)
    private var surface = LiveSurface()
    private var isMeasuring = false
    private var lastMeasure = Date.distantPast
    private var nodes: [SIMD3<Int32>: SCNNode] = [:]

    init() {
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.writesToDepthBuffer = false
        material.diffuse.wrapS = .clamp
        material.diffuse.wrapT = .clamp
        let sheet = SCNPlane(width: 1, height: 1)
        sheet.materials = [material]
        tint.geometry = sheet
        tint.simdPosition = [0, 0, -Self.tintDistance]
        tint.renderingOrder = 0
        tint.isHidden = true
    }

    func add(_ frame: ScanFile.Frame, pose: simd_float4x4, preview: UIImage, planes: [ScanFile.Plane], points: [MapPoint]) {
        guard let image = preview.cgImage else { return }
        let state = ProcessInfo.processInfo.thermalState
        let isCool = state != .serious && state != .critical
        let measures = isCool && !isMeasuring && -lastMeasure.timeIntervalSinceNow > Self.pause
        if measures {
            isMeasuring = true
            lastMeasure = .now
        }
        queue.async { [self] in
            if let picture = PhotoDepth.picture(image, PhotoDepth.small(frame, pose)) { surface.remember(picture) }
            guard measures else { return }
            let changed = surface.grow(planes: planes, points: points.map(\.position)).mapValues(Self.node)
            DispatchQueue.main.async { [self] in
                isMeasuring = false
                show(changed)
            }
        }
    }

    private func show(_ changed: [SIMD3<Int32>: SCNNode?]) {
        for (key, node) in changed {
            nodes[key]?.removeFromParentNode()
            nodes[key] = node
            if let node { pieces.addChildNode(node) }
        }
    }

    func show(_ grid: CoverageGrid, projection: simd_float4x4) {
        let width = 2 * Self.tintDistance / projection[0][0] * 1.02
        let height = 2 * Self.tintDistance / projection[1][1] * 1.02
        tint.simdScale = [width, height, 1]
        tint.geometry?.firstMaterial?.diffuse.contents = Self.picture(of: grid)
        tint.isHidden = false
    }

    static func picture(of grid: CoverageGrid) -> CGImage? {
        var bytes: [UInt8] = []
        for isCovered in grid.covered {
            let alpha: Float = isCovered ? 0.4 : 0.5
            bytes += [blue.x, blue.y, blue.z, 1].map { UInt8($0 * alpha * 255) }
        }
        return bytes.withUnsafeMutableBytes { buffer in
            CGContext(
                data: buffer.baseAddress, width: CoverageGrid.columns, height: CoverageGrid.rows,
                bitsPerComponent: 8, bytesPerRow: CoverageGrid.columns * 4,
                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)?.makeImage()
        }
    }

    static func node(_ mesh: LiveVolume.Mesh) -> SCNNode? {
        guard !mesh.triangles.isEmpty else { return nil }
        let source = SCNGeometrySource(vertices: mesh.positions.map { SCNVector3($0) })
        let element = SCNGeometryElement(indices: mesh.triangles, primitiveType: .triangles)
        let node = SCNNode()
        for isLines in [false, true] {
            let geometry = SCNGeometry(sources: [source], elements: [element])
            let material = SCNMaterial()
            material.lightingModel = .constant
            material.isDoubleSided = true
            if isLines {
                material.fillMode = .lines
                material.diffuse.contents = UIColor(white: 1, alpha: 0.6)
                material.writesToDepthBuffer = false
            } else {
                material.colorBufferWriteMask = []
                material.shaderModifiers = [.geometry: pushBack]
            }
            geometry.materials = [material]
            let part = SCNNode(geometry: geometry)
            part.renderingOrder = isLines ? 10 : -10
            node.addChildNode(part)
        }
        return node
    }
}
