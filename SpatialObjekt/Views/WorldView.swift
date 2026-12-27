import SceneKit
import SwiftUI

/// A finished scan as a 3D world to turn and zoom.
struct WorldView: View {
    let scan: Scan

    @StateObject private var world: WorldScene
    @State private var isExporting = false
    @State private var exported: ExportedFile?
    @State private var error: String?

    init(scan: Scan) {
        self.scan = scan
        _world = StateObject(wrappedValue: WorldScene(folder: scan.folder))
    }

    var body: some View {
        WorldSceneView(world: world)
            .ignoresSafeArea()
            .overlay(alignment: .top) {
                if world.isLoading {
                    ProgressView("Building preview")
                        .padding(12)
                        .background(.ultraThinMaterial, in: .capsule)
                        .padding(.top, 8)
                }
            }
            .overlay(alignment: .bottom) {
                VStack(spacing: 12) {
                    HStack(spacing: 8) {
                        layer("Surfaces", "square.3.layers.3d", $world.showsSurfaces)
                        layer("Points", "sparkles", $world.showsPoints)
                        layer("Photos", "photo.on.rectangle", $world.showsPhotos)
                    }
                    Text("Quick preview. The full 3D mesh is made on your computer.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 8)
            }
            .navigationTitle("\(scan.photoCount) photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if isExporting {
                    ProgressView()
                } else {
                    Button("Share", systemImage: "square.and.arrow.up", action: export)
                }
            }
            .task { await world.load() }
            .sheet(item: $exported) { ShareSheet(url: $0.url) }
            .alert("Something went wrong", isPresented: .isPresent($error)) {} message: { Text(error ?? "") }
    }

    private func layer(_ title: String, _ icon: String, _ isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            Label(title, systemImage: icon).font(.subheadline)
        }
        .toggleStyle(.button)
        .buttonBorderShape(.capsule)
    }

    private func export() {
        isExporting = true
        Task { @MainActor in
            defer { isExporting = false }
            do {
                exported = ExportedFile(url: try await ScanLibrary.export(scan))
            } catch {
                self.error = "Can't zip the scan. \(error.localizedDescription)"
            }
        }
    }
}

private struct WorldSceneView: UIViewRepresentable {
    let world: WorldScene

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = world.scene
        view.pointOfView = world.camera
        view.backgroundColor = .black
        view.antialiasingMode = .multisampling2X
        view.allowsCameraControl = true
        view.defaultCameraController.interactionMode = .orbitTurntable
        view.defaultCameraController.inertiaEnabled = true
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        // Turn around the middle of the place, not around the camera.
        view.defaultCameraController.target = SCNVector3(world.middle)
    }
}

@MainActor
final class WorldScene: ObservableObject {
    let scene = SCNScene()
    let camera = SCNNode()

    @Published private(set) var isLoading = true
    @Published private(set) var middle = SIMD3<Float>.zero
    @Published var showsSurfaces = true { didSet { surfaces.isHidden = !showsSurfaces } }
    @Published var showsPoints = true { didSet { points.isHidden = !showsPoints } }
    @Published var showsPhotos = true { didSet { photos.isHidden = !showsPhotos } }

    let surfaces = SCNNode()
    let points = SCNNode()
    let photos = SCNNode()
    private let folder: URL
    private var hasLoaded = false

    init(folder: URL) {
        self.folder = folder
        camera.camera = SCNCamera()
        camera.camera?.zNear = 0.05
        camera.camera?.zFar = 200
        for node in [camera, surfaces, points, photos] { scene.rootNode.addChildNode(node) }
    }

    func load() async {
        guard !hasLoaded else { return }
        hasLoaded = true
        defer { isLoading = false }
        let folder = folder
        let (file, tracked) = await Task.detached { () -> (ScanFile?, [MapPoint]) in
            let file = (try? Data(contentsOf: folder.appending(path: "scan.json")))
                .flatMap { try? JSONDecoder().decode(ScanFile.self, from: $0) }
            let points = (try? Data(contentsOf: folder.appending(path: PointFile.name))).map(PointFile.decode)
            return (file, points ?? [])
        }.value
        guard let file else { return }

        if !tracked.isEmpty { points.addChildNode(ScanMapScene.stars(tracked[...])) }
        let poses = file.frames.map { simd_float4x4(values: $0.transform) }
        aim(at: tracked.map(\.position) + poses.compactMap { $0?.position })

        let painter = PlanePainter(folder: folder, frames: file.frames)
        for plane in file.planes.sorted(by: { $0.width * $0.length > $1.width * $1.length })
        where plane.width * plane.length > 0.05 {
            if Task.isCancelled { return stopEarly() }
            let picture = await Task.detached(priority: .userInitiated) { painter.paint(plane) }.value
            if let picture, let node = Self.surface(plane, picture) { surfaces.addChildNode(node) }
        }
        for (frame, pose) in zip(file.frames, poses) {
            if Task.isCancelled { return stopEarly() }
            guard let pose else { continue }
            let url = folder.appending(path: "images/\(frame.file)")
            let small = await Task.detached(priority: .userInitiated) { PlanePainter.shrunk(url, side: 160) }.value
            guard let small else { continue }
            let upright = UIImage(cgImage: small, scale: 1, orientation: .right)
            photos.addChildNode(Self.photo(upright, pose))
        }
    }

    /// Leaving the screen cancels loading. Start again from nothing if it comes back.
    private func stopEarly() {
        for group in [surfaces, points, photos] { group.childNodes.forEach { $0.removeFromParentNode() } }
        hasLoaded = false
    }

    /// Looks down into the place from a corner, far enough away to fit it in.
    private func aim(at positions: [SIMD3<Float>]) {
        guard !positions.isEmpty else { return }
        // A few tracked points always land far away, so leave out the outer edges.
        func range(_ axis: Int) -> (low: Float, high: Float) {
            let values = positions.map { $0[axis] }.sorted()
            let cut = values.count / 25
            return (values[cut], values[values.count - 1 - cut])
        }
        let (x, y, z) = (range(0), range(1), range(2))
        middle = [(x.low + x.high) / 2, (y.low + y.high) / 2, (z.low + z.high) / 2]
        let radius = max(0.5, simd_length(SIMD3(x.high - x.low, y.high - y.low, z.high - z.low)) / 2)
        // An upright phone is narrow: SceneKit's 60 degrees run top to bottom.
        camera.simdPosition = middle + simd_normalize(SIMD3(0.55, 0.75, 0.8)) * radius * 3
        camera.simdLook(at: middle)
    }

    static func surface(_ plane: ScanFile.Plane, _ picture: CGImage) -> SCNNode? {
        guard let transform = simd_float4x4(values: plane.transform) else { return nil }
        let geometry = SCNPlane(width: CGFloat(plane.width), height: CGFloat(plane.length))
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = picture
        // Surfaces only show from inside the room, so you can look in from outside like a doll's
        // house. ARKit points a ceiling's normal up, which is out of the room.
        material.cullMode = plane.classification == "ceiling" ? .front : .back
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
        // SceneKit's planes stand up, ARKit's lie down.
        node.simdTransform = transform * simd_float4x4(simd_quatf(angle: -.pi / 2, axis: [1, 0, 0]))
        return node
    }

    private static func photo(_ picture: UIImage, _ pose: simd_float4x4) -> SCNNode {
        let node = ScanMapScene.framed(picture, width: 0.15)
        node.simdTransform = simd_float4x4(
            SIMD4(pose.portraitRight, 0), SIMD4(pose.portraitUp, 0), SIMD4(-pose.forward, 0),
            SIMD4(pose.position, 1))
        return node
    }
}
