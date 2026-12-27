import os
import SceneKit
import SwiftUI

/// A small live 3D view of the scan: tracked points like stars, with the photos floating among them.
/// It follows the phone from above and behind, turned so that the way the phone faces is up.
struct ScanMap: UIViewRepresentable {
    var points: [MapPoint]
    var photos: [MapPhoto]
    var pose: simd_float4x4

    func makeCoordinator() -> ScanMapScene { ScanMapScene() }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = context.coordinator.scene
        view.pointOfView = context.coordinator.camera
        view.delegate = context.coordinator
        view.backgroundColor = .clear
        view.antialiasingMode = .multisampling2X
        view.preferredFramesPerSecond = 30
        view.rendersContinuously = true
        view.isUserInteractionEnabled = false
        view.isAccessibilityElement = false
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.update(points: points, photos: photos, pose: pose)
    }

    /// Level directions to the camera's right and ahead of it.
    static func axes(of pose: simd_float4x4) -> (right: SIMD3<Float>, forward: SIMD3<Float>) {
        var ahead = pose.forward
        // Looking straight down has no heading, so use where the top of the phone points.
        if abs(ahead.y) > 0.95 { ahead = pose.portraitUp }
        ahead.y = 0
        guard simd_length(ahead) > 0.001 else { return ([1, 0, 0], [0, 0, -1]) }
        ahead = simd_normalize(ahead)
        return (simd_cross(ahead, [0, 1, 0]), ahead)
    }
}

final class ScanMapScene: NSObject, SCNSceneRendererDelegate {
    private static let viewDistance: Float = 3.4
    private static let viewTilt: Float = 60 * .pi / 180

    let scene = SCNScene()
    let camera = SCNNode()

    /// Sits at the phone and turns with it. The camera and the white ball hang off it.
    private let phone = SCNNode()
    private var pointCount = 0
    private var photoCount = 0

    private struct Motion {
        var target: (position: SIMD3<Float>, turn: simd_quatf)?
        var lastFrame: TimeInterval?
    }
    /// SceneKit draws on its own thread, while new positions arrive on the main thread.
    private let motion = OSAllocatedUnfairLock(uncheckedState: Motion())

    override init() {
        super.init()
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 46
        camera.camera?.zNear = 0.1
        camera.camera?.zFar = 40
        let tilt = simd_quatf(angle: -Self.viewTilt, axis: [1, 0, 0])
        camera.simdOrientation = tilt
        camera.simdPosition = tilt.act([0, 0, Self.viewDistance])
        phone.addChildNode(camera)

        let ball = SCNSphere(radius: 0.13)
        ball.firstMaterial?.lightingModel = .lambert
        ball.firstMaterial?.diffuse.contents = UIColor.white
        ball.firstMaterial?.readsFromDepthBuffer = false
        let ballNode = SCNNode(geometry: ball)
        ballNode.renderingOrder = 10
        phone.addChildNode(ballNode)

        for (type, intensity) in [(SCNLight.LightType.directional, 500.0), (.ambient, 600.0)] {
            let light = SCNNode()
            light.light = SCNLight()
            light.light?.type = type
            light.light?.intensity = intensity
            light.simdOrientation = simd_quatf(angle: -1.2, axis: [1, 0, 0])
            phone.addChildNode(light)
        }
        scene.rootNode.addChildNode(phone)
    }

    /// Adds what is new. Scans only ever grow, so nothing already in the scene has to change.
    func update(points: [MapPoint], photos: [MapPhoto], pose: simd_float4x4) {
        if points.count > pointCount {
            scene.rootNode.addChildNode(Self.stars(points[pointCount...]))
            pointCount = points.count
        }
        for photo in photos.dropFirst(photoCount) {
            scene.rootNode.addChildNode(Self.floating(photo))
        }
        photoCount = max(photoCount, photos.count)

        let target = (position: pose.position, turn: Self.heading(of: pose))
        let isFirst = motion.withLockUnchecked { motion in
            defer { motion.target = target }
            return motion.target == nil
        }
        if isFirst {
            phone.simdPosition = target.position
            phone.simdOrientation = target.turn
        }
    }

    /// Positions arrive a few times a second, so glide towards the newest one on every frame.
    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        let step = motion.withLockUnchecked { motion in
            defer { motion.lastFrame = time }
            return (target: motion.target, elapsed: motion.lastFrame.map { time - $0 } ?? 0)
        }
        guard let target = step.target else { return }
        let share = 1 - exp(-Float(step.elapsed) / 0.18)
        phone.simdPosition += (target.position - phone.simdPosition) * share
        phone.simdOrientation = simd_slerp(phone.simdOrientation, target.turn, share)
    }

    static func heading(of pose: simd_float4x4) -> simd_quatf {
        let forward = ScanMap.axes(of: pose).forward
        return simd_quatf(angle: atan2(-forward.x, -forward.z), axis: [0, 1, 0])
    }

    static func stars(_ points: ArraySlice<MapPoint>) -> SCNNode {
        let positions = SCNGeometrySource(vertices: points.map { SCNVector3($0.position) })
        // SceneKit takes vertex colours as linear light, and the photos' colours are sRGB.
        let colors = points.map { point in
            SIMD3<Float>(pow(point.color.x, 2.2), pow(point.color.y, 2.2), pow(point.color.z, 2.2))
        }
        let colorSource = SCNGeometrySource(
            data: colors.withUnsafeBytes { Data($0) }, semantic: .color, vectorCount: colors.count,
            usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: MemoryLayout<Float>.size,
            dataOffset: 0, dataStride: MemoryLayout<SIMD3<Float>>.stride)
        let element = SCNGeometryElement(indices: Array(0..<Int32(points.count)), primitiveType: .point)
        element.pointSize = 0.036
        element.minimumPointScreenSpaceRadius = 1.5
        element.maximumPointScreenSpaceRadius = 6
        let geometry = SCNGeometry(sources: [positions, colorSource], elements: [element])
        geometry.firstMaterial?.lightingModel = .constant
        return SCNNode(geometry: geometry)
    }

    private static func floating(_ photo: MapPhoto) -> SCNNode {
        let node = framed(photo.preview, width: 0.24)
        node.simdPosition = photo.pose.position
        // Upright photos would be thin slivers from above, so they lean back towards the viewer.
        node.simdOrientation = heading(of: photo.pose) * simd_quatf(angle: -0.75, axis: [1, 0, 0])
        return node
    }

    /// An upright photo with a white edge, standing up and facing +Z.
    static func framed(_ picture: UIImage, width: CGFloat) -> SCNNode {
        let size = CGSize(width: 96, height: 128)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        // Drawing it also turns the picture upright, which SceneKit wouldn't do by itself.
        let framed = UIGraphicsImageRenderer(size: size, format: format).image { context in
            UIColor.white.setFill()
            context.fill(CGRect(origin: .zero, size: size))
            picture.draw(in: CGRect(origin: .zero, size: size).insetBy(dx: 5, dy: 5))
        }
        let plane = SCNPlane(width: width, height: width * 4 / 3)
        plane.firstMaterial?.lightingModel = .constant
        plane.firstMaterial?.diffuse.contents = framed
        plane.firstMaterial?.isDoubleSided = true
        return SCNNode(geometry: plane)
    }
}
