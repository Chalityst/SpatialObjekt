import SceneKit
import SwiftUI

struct WorldView: View {
    private static let fewPhotos = 30

    let scan: Scan

    @StateObject private var world: WorldScene
    @State private var isExporting = false
    @State private var showsMap = false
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
                    Text(scan.photoCount < Self.fewPhotos
                        ? "Only \(scan.photoCount) photos, so this is a rough guess. Walk around and take 100 or more."
                        : "Quick preview. The full 3D mesh is made on your computer.")
                        .multilineTextAlignment(.center)
                        .padding(.horizontal)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(.bottom, 8)
            }
            .navigationTitle("\(scan.photoCount) photos")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.black.opacity(0.5), for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                if scan.place != nil {
                    Button("Map", systemImage: "map") { showsMap = true }
                }
                if isExporting {
                    ProgressView()
                } else {
                    Button("Share", systemImage: "square.and.arrow.up", action: export)
                }
            }
            .task { await world.load() }
            .sheet(item: $exported) { ShareSheet(url: $0.url) }
            .sheet(isPresented: $showsMap) { PlacesView(scans: [scan]) }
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
    @Published var showsPoints = false { didSet { points.isHidden = !showsPoints } }
    @Published var showsPhotos = false {
        didSet {
            photos.isHidden = !showsPhotos
            if showsPhotos { loadPhotos() }
        }
    }

    let surfaces = SCNNode()
    let points = SCNNode()
    let photos = SCNNode()
    private let folder: URL
    private var hasLoaded = false
    private var frames: [ScanFile.Frame] = []
    private var photoLoading: Task<Void, Never>?
    private static let mostPhotos = 150
    private static let mostSurfaces = 60

    init(folder: URL) {
        self.folder = folder
        camera.camera = SCNCamera()
        camera.camera?.zNear = 0.05
        camera.camera?.zFar = 2000
        photos.isHidden = true
        points.isHidden = true
        for node in [camera, surfaces, points, photos] { scene.rootNode.addChildNode(node) }
    }

    func load() async {
        guard !hasLoaded else { return }
        hasLoaded = true
        defer { isLoading = false }
        let folder = folder
        let built = await Task.detached(priority: .userInitiated) { Self.build(folder) }.value
        guard let built else { return }
        let (file, tracked, parts, reliefs, painter) = built

        if !tracked.isEmpty { points.addChildNode(ScanMapScene.stars(tracked[...])) }
        frames = file.frames
        if showsPhotos { loadPhotos() }
        let planes = file.planes.filter { $0.width * $0.length > 0.05 }
            .sorted { $0.width * $0.length > $1.width * $1.length }
            .prefix(Self.mostSurfaces)
        var places = tracked.map(\.position)
        places += frames.compactMap { simd_float4x4(values: $0.transform)?.position }
        for plane in planes { places += Self.corners(of: plane) }
        if !parts.isEmpty { places = parts.flatMap(\.positions) }
        for relief in reliefs { places += relief.triangles.map { relief.positions[Int($0)] } }
        aim(at: places)

        let side = parts.count > 80 ? 480 : 640
        for part in parts where !Task.isCancelled {
            let url = folder.appending(path: "images/\(part.file)")
            let picture = await Task.detached(priority: .userInitiated) { PlanePainter.shrunk(url, side: side) }.value
            if let picture {
                surfaces.addChildNode(Self.sheet(part.positions, part.textureSpots, part.triangles, picture, gain: part.gain))
            }
        }
        await withTaskGroup(of: (ScanFile.Plane, CGImage?).self) { group in
            var waiting = (parts.isEmpty ? Array(planes) : []).makeIterator()
            func startNext() {
                guard !Task.isCancelled, let plane = waiting.next() else { return }
                group.addTask(priority: .userInitiated) { (plane, painter.paint(plane)) }
            }
            for _ in 0..<3 { startNext() }
            for await (plane, picture) in group {
                if let picture, let node = Self.surface(plane, picture) { surfaces.addChildNode(node) }
                startNext()
            }
        }
        for relief in reliefs where !Task.isCancelled {
            let url = folder.appending(path: "images/\(relief.file)")
            let picture = await Task.detached(priority: .userInitiated) { PlanePainter.shrunk(url, side: 640) }.value
            if let picture { surfaces.addChildNode(Self.sheet(
                relief.positions, relief.textureSpots, relief.triangles, picture)) }
        }
        if Task.isCancelled { startOver() }
    }

    static func sheet(
        _ positions: [SIMD3<Float>], _ textureSpots: [SIMD2<Float>], _ triangles: [Int32], _ picture: CGImage,
        gain: Float = 1
    ) -> SCNNode {
        let geometry = SCNGeometry(
            sources: [
                SCNGeometrySource(vertices: positions.map { SCNVector3($0) }),
                SCNGeometrySource(textureCoordinates: textureSpots.map {
                    CGPoint(x: CGFloat($0.x), y: CGFloat($0.y))
                }),
            ],
            elements: [SCNGeometryElement(indices: triangles, primitiveType: .triangles)])
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = picture
        material.diffuse.intensity = CGFloat(pow(gain, 2.2))
        material.isDoubleSided = true
        geometry.materials = [material]
        return SCNNode(geometry: geometry)
    }

    private typealias Built = (
        file: ScanFile, points: [MapPoint], parts: [WorldMesh.Part], reliefs: [PhotoRelief],
        painter: PlanePainter)

    nonisolated private static func build(_ folder: URL) -> Built? {
        guard let data = try? Data(contentsOf: folder.appending(path: "scan.json")),
              var file = try? JSONDecoder().decode(ScanFile.self, from: data) else { return nil }
        let points = (try? Data(contentsOf: folder.appending(path: PointFile.name))).map(PointFile.decode) ?? []
        let steadyFrames = PhotoDepth.withoutJumps(file.frames)
        if steadyFrames.count < file.frames.count { file.planes = [] }
        let chosen = PhotoDepth.spread(steadyFrames)
        let maps = PhotoDepth.maps(folder: folder, frames: steadyFrames, for: chosen)
            .mapValues { $0.agreeing(with: points.map(\.position)) }
            .filter { $0.value.isSure.contains(true) }
        let found = PlaneFinder.find(
            in: PointCloud.off(file.planes, points).map(\.position) + PhotoDepth.points(maps),
            eyes: file.frames.compactMap { simd_float4x4(values: $0.transform)?.position })
        let measured = PlaneFinder.without(file.planes, found)
        try? JSONEncoder().encode(measured).write(
            to: folder.appending(path: ScanFile.surfacesName), options: .atomic)
        file.planes += measured
        let steady = PointCloud.withoutStrays(points)
        let parts = WorldMesh.make(maps: maps, frames: chosen, planes: file.planes)
        let reliefs = !parts.isEmpty ? [] : PhotoRelief.make(
            frames: chosen, planes: file.planes, points: steady.map(\.position), maps: maps)
        let painter = PlanePainter(
            folder: folder, frames: chosen.count < PhotoDepth.mostPhotos ? chosen : file.frames,
            planes: file.planes, maps: maps)
        return (file, PointCloud.off(file.planes, steady), parts, reliefs, painter)
    }

    func loadPhotos() {
        guard photoLoading == nil, !frames.isEmpty else { return }
        let step = max(1, Int((Double(frames.count) / Double(Self.mostPhotos)).rounded(.up)))
        let chosen = stride(from: 0, to: frames.count, by: step).map { frames[$0] }
        photoLoading = Task { [weak self, folder] in
            for frame in chosen {
                guard let pose = simd_float4x4(values: frame.transform) else { continue }
                let url = folder.appending(path: "images/\(frame.file)")
                let small = await Task.detached { PlanePainter.shrunk(url, side: 160) }.value
                guard let self, !Task.isCancelled else { return }
                guard let small else { continue }
                let upright = UIImage(cgImage: small, scale: 1, orientation: .right)
                self.photos.addChildNode(Self.photo(upright, pose))
            }
        }
    }

    private func startOver() {
        photoLoading?.cancel()
        photoLoading = nil
        for group in [surfaces, points, photos] { group.childNodes.forEach { $0.removeFromParentNode() } }
        hasLoaded = false
    }

    private static func corners(of plane: ScanFile.Plane) -> [SIMD3<Float>] {
        guard let transform = simd_float4x4(values: plane.transform) else { return [] }
        return [(-1, -1), (-1, 1), (1, -1), (1, 1)].map { (x: Float, z: Float) in
            let corner = transform * SIMD4(x * plane.width / 2, 0, z * plane.length / 2, 1)
            return SIMD3(corner.x, corner.y, corner.z)
        }
    }

    private func aim(at positions: [SIMD3<Float>]) {
        guard !positions.isEmpty else { return }
        func range(_ axis: Int) -> (low: Float, high: Float) {
            let values = positions.map { $0[axis] }.sorted()
            let cut = values.count / 25
            return (values[cut], values[values.count - 1 - cut])
        }
        let (x, y, z) = (range(0), range(1), range(2))
        middle = [(x.low + x.high) / 2, (y.low + y.high) / 2, (z.low + z.high) / 2]
        let side = viewSide(wide: x.high - x.low, deep: z.high - z.low)
        camera.simdPosition = middle + side * Self.distance(toSee: positions, around: middle, from: side)
        camera.simdLook(at: middle)
    }

    static func distance(
        toSee positions: [SIMD3<Float>], around middle: SIMD3<Float>, from side: SIMD3<Float>
    ) -> Float {
        let right = simd_normalize(simd_cross([0, 1, 0], side))
        let up = simd_cross(side, right)
        let needed = positions.map { position -> Float in
            let offset = position - middle
            let across = abs(simd_dot(offset, right)) / 0.24
            let upright = abs(simd_dot(offset, up)) / 0.4
            return max(across, upright) + simd_dot(offset, side)
        }.sorted()
        return max(1, needed[(needed.count - 1) * 24 / 25])
    }

    private func viewSide(wide: Float, deep: Float) -> SIMD3<Float> {
        if max(wide, deep) > 2.5 * min(wide, deep) {
            return simd_normalize(wide > deep ? SIMD3(1, 0.8, 0.15) : SIMD3(0.15, 0.8, 1))
        }
        var ahead = SIMD3<Float>.zero
        for frame in frames { ahead += simd_float4x4(values: frame.transform)?.forward ?? .zero }
        ahead /= Float(max(frames.count, 1))
        ahead.y = 0
        guard simd_length(ahead) > 0.35 else { return simd_normalize(SIMD3(0.55, 0.75, 0.8)) }
        return simd_normalize(-simd_normalize(ahead) + [0, 0.45, 0])
    }

    static func surface(_ plane: ScanFile.Plane, _ picture: CGImage) -> SCNNode? {
        guard let transform = simd_float4x4(values: plane.transform) else { return nil }
        let geometry = SCNPlane(width: CGFloat(plane.width), height: CGFloat(plane.length))
        let material = SCNMaterial()
        material.lightingModel = .constant
        material.diffuse.contents = picture
        material.cullMode = plane.classification == "ceiling" ? .front : .back
        geometry.materials = [material]
        let node = SCNNode(geometry: geometry)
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
