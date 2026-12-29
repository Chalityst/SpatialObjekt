import ARKit
import os
import SceneKit
import SwiftUI

struct ScanMap: UIViewRepresentable {
    var points: [MapPoint]
    var photos: [MapPhoto]
    var pose: simd_float4x4
    var session: ARSession?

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
        context.coordinator.session = session
        context.coordinator.update(points: points, photos: photos, pose: pose)
    }

    static func axes(of pose: simd_float4x4) -> (right: SIMD3<Float>, forward: SIMD3<Float>) {
        var ahead = pose.forward
        if abs(ahead.y) > 0.95 { ahead = pose.portraitUp }
        ahead.y = 0
        guard simd_length(ahead) > 0.001 else { return ([1, 0, 0], [0, 0, -1]) }
        ahead = simd_normalize(ahead)
        return (simd_cross(ahead, [0, 1, 0]), ahead)
    }
}

final class ScanMapScene: NSObject, SCNSceneRendererDelegate {
    private static let viewDistance: Float = 0.67
    private static let pointsPerNode = 1000
    private static let mostPhotos = 100
    private static let fadeNearView = """
        #pragma transparent
        #pragma body
        _output.color *= smoothstep(0.42, 0.62, length(_surface.position));
        """

    let scene = SCNScene()
    let camera = SCNNode()
    weak var session: ARSession?

    private let phone = SCNNode()
    private var pointCount = 0
    private var firstOpenPoint = 0
    private var openPoints: SCNNode?
    private var lastPhotos: [Int] = []
    private var nodesByPhoto: [Int: SCNNode] = [:]
    var photoNodes: [SCNNode] { lastPhotos.compactMap { nodesByPhoto[$0] } }

    private struct Motion {
        var target: (position: SIMD3<Float>, turn: simd_quatf)?
        var lastFrame: TimeInterval?
    }
    private let motion = OSAllocatedUnfairLock(uncheckedState: Motion())

    override init() {
        super.init()
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 60
        camera.camera?.zNear = 0.05
        camera.camera?.zFar = 40
        camera.simdPosition = [0, 0, Self.viewDistance]
        phone.addChildNode(camera)

        let ball = SCNSphere(radius: 0.044)
        ball.firstMaterial?.lightingModel = .lambert
        ball.firstMaterial?.diffuse.contents = UIColor.white
        ball.firstMaterial?.readsFromDepthBuffer = false
        let dot = SCNNode(geometry: ball)
        dot.renderingOrder = 10
        phone.addChildNode(dot)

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

    func update(points: [MapPoint], photos: [MapPhoto], pose: simd_float4x4) {
        if points.count > pointCount { addStars(points) }
        if photos.count != lastPhotos.count || photos.last?.id != lastPhotos.last { showPhotos(photos) }
        if lastPhotos.count > Self.mostPhotos { showNearestPhotos(to: pose.position) }

        let target = (position: pose.position, turn: Self.direction(of: pose))
        let isFirst = motion.withLockUnchecked { motion in
            defer { motion.target = target }
            return motion.target == nil
        }
        if isFirst {
            phone.simdPosition = target.position
            phone.simdOrientation = target.turn
        }
    }

    private func showPhotos(_ photos: [MapPhoto]) {
        lastPhotos = photos.map(\.id)
        let current = Set(lastPhotos)
        for (id, node) in nodesByPhoto where !current.contains(id) {
            node.removeFromParentNode()
            nodesByPhoto[id] = nil
        }
        for photo in photos where nodesByPhoto[photo.id] == nil {
            let node = Self.floating(photo)
            nodesByPhoto[photo.id] = node
            scene.rootNode.addChildNode(node)
        }
    }

    private func addStars(_ points: [MapPoint]) {
        while pointCount < points.count {
            let end = min(firstOpenPoint + Self.pointsPerNode, points.count)
            let node = Self.stars(points[firstOpenPoint..<end], size: 0.02, largest: 8)
            node.geometry?.firstMaterial?.shaderModifiers = [.fragment: Self.fadeNearView]
            openPoints?.removeFromParentNode()
            scene.rootNode.addChildNode(node)
            pointCount = end
            let isFull = end == firstOpenPoint + Self.pointsPerNode
            openPoints = isFull ? nil : node
            if isFull { firstOpenPoint = end }
        }
    }

    private func showNearestPhotos(to position: SIMD3<Float>) {
        let photoNodes = photoNodes
        let distances = photoNodes.map { simd_distance_squared($0.simdPosition, position) }
        let limit = distances.sorted()[Self.mostPhotos - 1]
        for (node, distance) in zip(photoNodes, distances) where node.isHidden != (distance > limit) {
            node.isHidden.toggle()
        }
    }

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        let step = motion.withLockUnchecked { motion in
            defer { motion.lastFrame = time }
            return (target: motion.target, elapsed: motion.lastFrame.map { time - $0 } ?? 0)
        }
        if let pose = session?.currentFrame?.camera.transform {
            phone.simdPosition = pose.position
            phone.simdOrientation = Self.direction(of: pose)
            return
        }
        guard let target = step.target else { return }
        let share = 1 - exp(-Float(step.elapsed) / 0.12)
        phone.simdPosition += (target.position - phone.simdPosition) * share
        phone.simdOrientation = simd_slerp(phone.simdOrientation, target.turn, share)
    }

    static func heading(of pose: simd_float4x4) -> simd_quatf {
        let forward = ScanMap.axes(of: pose).forward
        return simd_quatf(angle: atan2(-forward.x, -forward.z), axis: [0, 1, 0])
    }

    static func direction(of pose: simd_float4x4) -> simd_quatf {
        let pitch = asin(max(-1, min(1, pose.forward.y)))
        return heading(of: pose) * simd_quatf(angle: pitch, axis: [1, 0, 0])
    }

    static func stars(_ points: ArraySlice<MapPoint>, size: CGFloat = 0.036, largest: CGFloat = 6) -> SCNNode {
        let positions = SCNGeometrySource(vertices: points.map { SCNVector3($0.position) })
        let colors = points.map { point in
            SIMD3<Float>(pow(point.color.x, 2.2), pow(point.color.y, 2.2), pow(point.color.z, 2.2))
        }
        let colorSource = SCNGeometrySource(
            data: colors.withUnsafeBytes { Data($0) }, semantic: .color, vectorCount: colors.count,
            usesFloatComponents: true, componentsPerVector: 3, bytesPerComponent: MemoryLayout<Float>.size,
            dataOffset: 0, dataStride: MemoryLayout<SIMD3<Float>>.stride)
        let element = SCNGeometryElement(indices: Array(0..<Int32(points.count)), primitiveType: .point)
        element.pointSize = size
        element.minimumPointScreenSpaceRadius = 1.5
        element.maximumPointScreenSpaceRadius = largest
        let geometry = SCNGeometry(sources: [positions, colorSource], elements: [element])
        geometry.firstMaterial?.lightingModel = .constant
        return SCNNode(geometry: geometry)
    }

    private static func floating(_ photo: MapPhoto) -> SCNNode {
        let node = framed(photo.preview, width: 0.14)
        node.simdPosition = photo.pose.position
        node.simdOrientation = direction(of: photo.pose)
        node.geometry?.firstMaterial?.shaderModifiers = [.fragment: fadeNearView]
        node.geometry?.firstMaterial?.writesToDepthBuffer = false
        return node
    }

    static func framed(_ picture: UIImage, width: CGFloat) -> SCNNode {
        let size = CGSize(width: 96, height: 128)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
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
