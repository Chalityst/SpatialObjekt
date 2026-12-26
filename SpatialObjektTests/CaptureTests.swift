import simd
import SwiftUI
import XCTest
@testable import SpatialObjekt

final class CaptureTests: XCTestCase {
    private func pose(x: Float = 0, turn: Float = 0) -> simd_float4x4 {
        var matrix = simd_float4x4(simd_quatf(angle: turn, axis: [0, 1, 0]))
        matrix.columns.3 = [x, 0, 0, 1]
        return matrix
    }

    // MARK: Auto shutter

    func testTakesPhotosBySpacing() {
        var gate = CaptureGate()
        func step(_ pose: simd_float4x4, _ time: Double) -> CaptureGate.Decision {
            gate.update(pose: pose, time: time, exposure: 0.004, focalLength: 1450)
        }
        XCTAssertEqual(step(pose(), 0), .wait, "speed is unknown on the first frame")
        XCTAssertEqual(step(pose(), 1), .capture)
        gate.photoTaken(at: pose())
        XCTAssertEqual(step(pose(x: 0.1), 2), .wait)
        XCTAssertEqual(step(pose(x: 0.21), 3), .capture)
        XCTAssertEqual(step(pose(turn: 0.25), 4), .capture)
    }

    func testRefusesBlurredPhotos() {
        var gate = CaptureGate()
        _ = gate.update(pose: pose(), time: 0, exposure: 0.02, focalLength: 1450)
        // 1 rad/s at 1/50 s smears about 29 pixels.
        XCTAssertEqual(
            gate.update(pose: pose(turn: 0.1), time: 0.1, exposure: 0.02, focalLength: 1450), .tooFast)
    }

    // MARK: Coverage

    private func photo(x: Float) -> Coverage.Photo {
        let frame = ScanFile.Frame(
            file: "", width: 1920, height: 1440, fx: 1450, fy: 1450, cx: 960, cy: 720, time: 0, transform: [])
        return Coverage.Photo(frame, pose: pose(x: x))
    }

    func testCoverageNeedsTwoPhotosThatSeeThePoint() {
        let point = SIMD3<Float>(0, 0, -2)
        XCTAssertFalse(Coverage.isCovered(point, from: .zero, by: [photo(x: 0)]))
        XCTAssertTrue(Coverage.isCovered(point, from: .zero, by: [photo(x: 0), photo(x: 0.3)]))
        XCTAssertFalse(Coverage.isCovered([0, 0, 2], from: .zero, by: [photo(x: 0), photo(x: 0.3)]), "behind")
        XCTAssertFalse(Coverage.isCovered([3, 0, -2], from: .zero, by: [photo(x: 0), photo(x: 0.3)]), "outside")
    }

    func testPortraitAxes() {
        // Upright, ARKit's camera X axis points down the phone.
        let upright = simd_float4x4(simd_quatf(angle: -.pi / 2, axis: [0, 0, 1]))
        XCTAssertEqual(simd_distance(upright.portraitUp, [0, 1, 0]), 0, accuracy: 1e-5)
        XCTAssertEqual(simd_distance(upright.portraitRight, [1, 0, 0]), 0, accuracy: 1e-5)
        let axes = ScanMap.axes(of: upright)
        XCTAssertEqual(simd_distance(axes.right, [1, 0, 0]), 0, accuracy: 1e-5)
        XCTAssertEqual(simd_distance(axes.forward, [0, 0, -1]), 0, accuracy: 1e-5)
    }

    // MARK: File format

    func testPlaneOffsetIsFoldedIntoItsTransform() {
        let placed = ScanFile.Plane.placement(anchor: pose(x: 1), center: [0.5, 0, 0], rotation: .pi / 2)
        XCTAssertEqual(placed.position.x, 1.5, accuracy: 1e-5)
        XCTAssertEqual(placed.columns.0.z, -1, accuracy: 1e-5)
    }

    /// The PC tool's tests load the same file, so this fails when the two formats drift apart.
    func testReadsAndWritesTheSharedFormat() throws {
        let url = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../pc/tests/fixtures/scan.json")
        let data = try Data(contentsOf: url)
        let file = try JSONDecoder().decode(ScanFile.self, from: data)
        XCTAssertEqual(file.version, ScanFile.currentVersion)
        let written = try JSONSerialization.jsonObject(with: JSONEncoder().encode(file)) as? NSDictionary
        let original = try JSONSerialization.jsonObject(with: data) as? NSDictionary
        XCTAssertEqual(written, original)
    }

    func testExportZipsTheScan() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appending(path: "scan.json"))
        let scan = Scan(folder: folder, name: "Test", date: .now, photoCount: 0, surfaceCount: 0, firstPhoto: nil)
        let zip = try await ScanLibrary.export(scan)
        XCTAssertEqual(try Data(contentsOf: zip).prefix(2), Data("PK".utf8))
    }

    // MARK: Screen

    /// The simulator has no camera, so this draws the controls over a plain background. CI keeps
    /// the pictures so that layout changes can be looked at.
    @MainActor
    func testDrawsTheCaptureScreen() throws {
        var points: [MapPoint] = []
        for i in 0..<900 {
            let a = Float(i) * 0.7
            let r = 1.6 + 0.9 * abs(sin(Float(i) * 1.3))
            points.append(MapPoint(
                position: [r * cos(a), 0, r * sin(a)],
                color: [0.6 + 0.4 * sin(a), 0.55, 0.5 + 0.4 * cos(a)]))
        }
        let preview = UIGraphicsImageRenderer(size: CGSize(width: 60, height: 80)).image { context in
            UIColor.systemOrange.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 60, height: 80))
        }
        let photos = (0..<14).map { i -> MapPhoto in
            let angle = Float(i) * 0.4
            var photo = pose(turn: -angle)
            photo.columns.3 = [1.2 * cos(angle), 0, 1.2 * sin(angle), 1]
            return MapPhoto(id: i, pose: photo, preview: preview)
        }
        var grid = CoverageGrid()
        for i in grid.covered.indices {
            grid.covered[i] = i % CoverageGrid.columns < 5 + i / CoverageGrid.columns / 4
        }

        try draw("capture-start", photoCount: 0, isRunning: false, hint: "Tap the button, then walk slowly",
                 map: ScanMap(points: [], photos: [], pose: pose()), preview: nil, grid: nil)
        try draw("capture-running", photoCount: 66, isRunning: true, hint: "Move slower",
                 map: ScanMap(points: points, photos: photos, pose: pose()), preview: preview, grid: grid)
    }

    @MainActor
    func testDrawsTheOtherScreens() throws {
        let library = ScanLibrary()
        library.scans.forEach(library.delete)
        try draw("library-empty", LibraryView().environmentObject(library))

        for (photos, planes, color) in [(184, 9, UIColor.systemTeal), (66, 4, .systemOrange)] {
            let new = library.newFolder(now: Date(timeIntervalSinceReferenceDate: Double(photos) * 1e6))
            try FileManager.default.createDirectory(
                at: new.folder.appending(path: "images"), withIntermediateDirectories: true)
            let photo = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300)).image { context in
                color.setFill()
                context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            }
            try XCTUnwrap(photo.jpegData(compressionQuality: 0.8))
                .write(to: new.folder.appending(path: "images/00001.jpg"))
            let frame = ScanFile.Frame(
                file: "00001.jpg", width: 400, height: 300, fx: 1, fy: 1, cx: 1, cy: 1, time: 0, transform: [])
            let plane = ScanFile.Plane(
                alignment: "horizontal", classification: "floor", width: 1, length: 1, transform: [])
            let file = ScanFile(
                name: new.name, device: "iPhone", frames: Array(repeating: frame, count: photos),
                planes: Array(repeating: plane, count: planes))
            try JSONEncoder().encode(file).write(to: new.folder.appending(path: "scan.json"))
        }
        library.reload()
        XCTAssertEqual(library.scans.count, 2)
        try draw("library", LibraryView().environmentObject(library))
        try draw("help", CaptureHelp())
        library.scans.forEach(library.delete)
        XCTAssertTrue(library.scans.isEmpty)
    }

    @MainActor
    private func draw(
        _ name: String, photoCount: Int, isRunning: Bool, hint: String?, map: ScanMap,
        preview: UIImage?, grid: CoverageGrid?
    ) throws {
        let screen = ZStack {
            LinearGradient(colors: [.brown, .gray], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            if let grid { CoverageOverlay(grid: grid).ignoresSafeArea() }
            CaptureControls(
                mode: .auto, isRunning: isRunning, hint: hint, photoCount: photoCount,
                lastPreview: preview, map: map, select: { _ in }, shutter: {}, close: {}, finish: {})
        }
        try draw(name, screen)
    }

    @MainActor
    private func draw(_ name: String, _ screen: some View) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: screen.preferredColorScheme(.dark))
        window.overrideUserInterfaceStyle = .dark
        window.makeKeyAndVisible()
        RunLoop.main.run(until: .now + 1)
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        window.isHidden = true
        let data = try XCTUnwrap(image.pngData())
        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../build/screens")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appending(path: "\(name).png"))
    }
}
