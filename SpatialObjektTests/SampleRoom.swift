import SceneKit
import UIKit
@testable import SpatialObjekt

enum SampleRoom {
    private struct Surface {
        var name: String
        var alignment: String
        var size: SIMD2<Float>
        var transform: simd_float4x4
        var picture: UIImage
    }

    static func photograph(
        into folder: URL, copies: Int = 1, findsPlanes: Bool = true, findsPoints: Bool = true
    ) throws -> Int {
        try FileManager.default.createDirectory(
            at: folder.appending(path: "images"), withIntermediateDirectories: true)
        let surfaces = surfaces()

        let scene = SCNScene()
        for surface in surfaces {
            let geometry = SCNPlane(width: CGFloat(surface.size.x), height: CGFloat(surface.size.y))
            geometry.firstMaterial?.diffuse.contents = surface.picture
            geometry.firstMaterial?.lightingModel = .constant
            let node = SCNNode(geometry: geometry)
            node.simdTransform = surface.transform * simd_float4x4(simd_quatf(angle: -.pi / 2, axis: [1, 0, 0]))
            scene.rootNode.addChildNode(node)
        }
        let size = CGSize(width: 1920, height: 1440)
        let focal: Float = 1440
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.zNear = 0.05
        camera.camera?.fieldOfView = CGFloat(2 * atan(Float(size.height) / 2 / focal) * 180 / .pi)
        scene.rootNode.addChildNode(camera)
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice())
        renderer.scene = scene
        renderer.pointOfView = camera

        var file = ScanFile(name: "Room", device: "Simulator")
        for i in 0..<32 {
            let share = Float(i % 16) / 15
            let isLow = i < 16
            let eye = SIMD3<Float>(1.5 - share * 2.2, isLow ? 0.1 : 0.4, -0.5 + share * 2)
            let target = SIMD3<Float>(-1.6 + share * 2.2, isLow ? -0.9 : -0.2, -1.5)
            camera.simdPosition = eye
            camera.simdLook(at: target)
            camera.simdOrientation *= simd_quatf(angle: -.pi / 2, axis: [0, 0, 1])
            let name = String(format: "%05d.jpg", i + 1)
            let photo = renderer.snapshot(atTime: 0, with: size, antialiasingMode: .multisampling4X)
            try photo.jpegData(compressionQuality: 0.9)?.write(to: folder.appending(path: "images/\(name)"))
            file.frames.append(ScanFile.Frame(
                file: name, width: 1920, height: 1440, fx: focal, fy: focal, cx: 960, cy: 720,
                time: Double(i), transform: camera.simdWorldTransform.values))
        }
        let originals = file.frames
        for copy in 1..<max(copies, 2) where copies > 1 {
            for var frame in originals {
                let name = "\(copy)-\(frame.file)"
                try FileManager.default.linkItem(
                    at: folder.appending(path: "images/\(frame.file)"), to: folder.appending(path: "images/\(name)"))
                frame.file = name
                file.frames.append(frame)
            }
        }
        file.planes = !findsPlanes ? [] : surfaces.map {
            ScanFile.Plane(
                alignment: $0.alignment, classification: $0.name, width: $0.size.x, length: $0.size.y,
                transform: $0.transform.values)
        }

        var points: [MapPoint] = []
        for surface in surfaces {
            for _ in 0..<500 {
                let spot = surface.transform * SIMD4<Float>(
                    .random(in: -0.5...0.5) * surface.size.x, .random(in: -0.03...0.03),
                    .random(in: -0.5...0.5) * surface.size.y, 1)
                points.append(MapPoint(position: [spot.x, spot.y, spot.z], color: .random(in: 0.4...1)))
            }
        }
        for _ in 0..<600 {
            let direction = simd_normalize(SIMD3<Float>.random(in: -1...1))
            points.append(MapPoint(
                position: [1.2, -0.95, 0.4] + direction * [0.28, 0.4, 0.28],
                color: [0.2, .random(in: 0.5...0.8), 0.3]))
        }
        for _ in 0..<80 {
            points.append(MapPoint(position: .random(in: -4...4), color: .one))
        }
        if !findsPoints { points = [] }
        try JSONEncoder().encode(file).write(to: folder.appending(path: "scan.json"))
        try PointFile.encode(points).write(to: folder.appending(path: PointFile.name))
        return points.count
    }

    private static func surfaces() -> [Surface] {
        func place(_ position: SIMD3<Float>, x: SIMD3<Float>, normal: SIMD3<Float>) -> simd_float4x4 {
            simd_float4x4(
                SIMD4(x, 0), SIMD4(normal, 0), SIMD4(simd_cross(x, normal), 0), SIMD4(position, 1))
        }
        return [
            Surface(name: "floor", alignment: "horizontal", size: [4, 3.6],
                    transform: place([0, -1.4, 0], x: [1, 0, 0], normal: [0, 1, 0]), picture: wood(planks: 12)),
            Surface(name: "wall", alignment: "vertical", size: [4, 2.4],
                    transform: place([0, -0.2, -1.8], x: [1, 0, 0], normal: [0, 0, 1]), picture: shelves()),
            Surface(name: "wall", alignment: "vertical", size: [3.6, 2.4],
                    transform: place([-2, -0.2, 0], x: [0, 0, -1], normal: [1, 0, 0]), picture: window()),
            Surface(name: "table", alignment: "horizontal", size: [1.4, 0.7],
                    transform: place([-0.6, -0.65, -0.9], x: [1, 0, 0], normal: [0, 1, 0]), picture: desk()),
        ]
    }

    private static func picture(_ width: CGFloat, _ height: CGFloat, _ draw: (CGRect) -> Void) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { _ in
            draw(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    private static func fill(_ color: UIColor, _ rect: CGRect) {
        color.setFill()
        UIRectFill(rect)
    }

    private static func wood(planks: Int) -> UIImage {
        picture(800, 720) { area in
            for i in 0..<planks {
                let height = area.height / CGFloat(planks)
                let shade = 0.5 + 0.12 * CGFloat(i * 7 % 5) / 5
                fill(UIColor(red: shade, green: shade * 0.72, blue: shade * 0.48, alpha: 1),
                     CGRect(x: 0, y: CGFloat(i) * height, width: area.width, height: height - 2))
            }
        }
    }

    private static func shelves() -> UIImage {
        let colors: [UIColor] = [.systemTeal, .white, .systemYellow, .systemBlue, .lightGray, .systemGreen, .systemPink]
        return picture(1000, 600) { area in
            fill(UIColor(white: 0.16, alpha: 1), area)
            for shelf in 0..<4 {
                for book in 0..<48 {
                    let height = CGFloat(85 + (book * 13 + shelf * 7) % 40)
                    fill(colors[(book * 5 + shelf * 3) % colors.count], CGRect(
                        x: CGFloat(book) * 21 + 4, y: CGFloat(shelf) * 150 + 140 - height, width: 17, height: height))
                }
            }
            let orange = UIColor(red: 0.9, green: 0.3, blue: 0.1, alpha: 1)
            for i in 0...4 { fill(orange, CGRect(x: 0, y: CGFloat(i) * 150 - 10, width: 1000, height: 16)) }
            for i in 0...4 { fill(orange, CGRect(x: CGFloat(i) * 247, y: 0, width: 12, height: 600)) }
        }
    }

    private static func window() -> UIImage {
        picture(900, 600) { area in
            fill(UIColor(red: 0.85, green: 0.86, blue: 0.78, alpha: 1), area)
            fill(.white, CGRect(x: 230, y: 70, width: 440, height: 290))
            for i in 0..<2 {
                fill(UIColor(red: 0.55, green: 0.78, blue: 0.95, alpha: 1),
                     CGRect(x: 245 + CGFloat(i) * 212, y: 85, width: 198, height: 260))
            }
            fill(UIColor(red: 0.55, green: 0.4, blue: 0.3, alpha: 1), CGRect(x: 0, y: 575, width: 900, height: 25))
        }
    }

    private static func desk() -> UIImage {
        picture(560, 280) { area in
            fill(UIColor(red: 0.72, green: 0.48, blue: 0.28, alpha: 1), area)
            fill(.white, CGRect(x: 50, y: 60, width: 120, height: 160))
            fill(.systemGreen, CGRect(x: 60, y: 80, width: 100, height: 20))
            fill(.darkGray, CGRect(x: 230, y: 130, width: 250, height: 100))
        }
    }
}
