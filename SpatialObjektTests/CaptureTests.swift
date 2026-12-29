import CoreLocation
import SceneKit
import SwiftUI
import XCTest
@testable import SpatialObjekt

final class CaptureTests: XCTestCase {
    private func pose(x: Float = 0, turn: Float = 0) -> simd_float4x4 {
        var matrix = simd_float4x4(simd_quatf(angle: turn, axis: [0, 1, 0]))
        matrix.columns.3 = [x, 0, 0, 1]
        return matrix
    }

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

    private func photosWhile(turning degrees: Float, walking speed: Float, exposure: Double) -> Int {
        var gate = CaptureGate()
        var count = 0
        for i in 0..<600 {
            let time = Double(i) / 60
            let now = pose(x: Float(time) * speed, turn: Float(time) * degrees * .pi / 180)
            if gate.update(pose: now, time: time, exposure: exposure, focalLength: 1450) == .capture {
                gate.photoTaken(at: now)
                count += 1
            }
        }
        return count
    }

    func testAutoKeepsTakingPhotosWhileMoving() {
        XCTAssertGreaterThanOrEqual(photosWhile(turning: 0, walking: 0.5, exposure: 1 / 60), 20)
        XCTAssertGreaterThanOrEqual(photosWhile(turning: 14, walking: 0, exposure: 1 / 60), 25)
        XCTAssertGreaterThanOrEqual(photosWhile(turning: 20, walking: 0.3, exposure: 1 / 100), 25)
        XCTAssertLessThanOrEqual(photosWhile(turning: 40, walking: 0, exposure: 1 / 100), 34, "0.3 s apart")
        XCTAssertEqual(photosWhile(turning: 0, walking: 0, exposure: 1 / 60), 1, "standing still")
        XCTAssertEqual(photosWhile(turning: 90, walking: 0, exposure: 1 / 60), 0, "far too fast")
    }

    func testCloseThingsNeedSmallerSteps() {
        for (depth, expected) in [(Float(0.7), CaptureGate.Decision.capture), (3, .wait)] {
            var gate = CaptureGate()
            gate.depth = depth
            _ = gate.update(pose: pose(), time: 0, exposure: 0.004, focalLength: 1450)
            gate.photoTaken(at: pose())
            XCTAssertEqual(gate.update(pose: pose(x: 0.08), time: 1, exposure: 0.004, focalLength: 1450), expected)
        }
        XCTAssertEqual(CaptureGate.spacing(photos: 100, limit: 500), 1)
        XCTAssertGreaterThan(CaptureGate.spacing(photos: 450, limit: 500), 2)
    }

    private func arrive(blurOf blur: Float, last: simd_float4x4, now: simd_float4x4) -> (CaptureGate, CaptureGate.Decision) {
        var gate = CaptureGate()
        gate.photoTaken(at: last)
        var before = now
        before.columns.3.x -= blur * 1.5 / 1000
        _ = gate.update(pose: before, time: 0, exposure: 0.01, focalLength: 1000)
        let decision = gate.update(pose: now, time: 0.01, exposure: 0.01, focalLength: 1000)
        XCTAssertEqual(gate.blur, blur, accuracy: 0.1)
        return (gate, decision)
    }

    private func taken(_ id: Int, x: Float, blur: Float) -> Coverage.Photo {
        var result = photo(x: x)
        result.id = id
        result.blur = blur
        return result
    }

    func testRetakesABlurredPhotoWhenPannedBack() {
        let photos = [taken(1, x: 0, blur: 10), taken(2, x: 1, blur: 2)]
        let (back, due) = arrive(blurOf: 2, last: pose(x: 1), now: pose(x: 0.05))
        XCTAssertEqual(back.choose(due, pose: pose(x: 0.05), uncovered: 0, photos: photos), .replace(1))
        let (again, dueAgain) = arrive(blurOf: 9, last: pose(x: 1), now: pose(x: 0.05))
        XCTAssertEqual(
            again.choose(dueAgain, pose: pose(x: 0.05), uncovered: 0, photos: photos), .skip, "not sharper")
    }

    func testPansOverFinishedAreasWithoutNewPhotos() {
        let photos = [taken(1, x: 0, blur: 2), taken(2, x: 1, blur: 2)]
        let (gate, due) = arrive(blurOf: 1, last: pose(x: 1), now: pose(x: 0.05))
        XCTAssertEqual(gate.choose(due, pose: pose(x: 0.05), uncovered: 0, photos: photos), .skip)
        XCTAssertEqual(gate.choose(due, pose: pose(x: 0.12), uncovered: 0, photos: photos), .add, "new view")
        XCTAssertEqual(gate.choose(due, pose: pose(x: 0.12), uncovered: 0.5, photos: photos), .add, "weak area")
        XCTAssertEqual(gate.choose(due, pose: pose(x: 0.05), uncovered: 0.5, photos: photos), .skip, "same spot")
    }

    func testBlurredPhotosAndTurningOnTheSpotDoNotCover() {
        let point = SIMD3<Float>(0, 0, -2)
        XCTAssertFalse(Coverage.isCovered(point, from: .zero, by: [photo(x: 0), photo(x: 0.01)]))
        XCTAssertFalse(Coverage.isCovered(point, from: .zero, by: [photo(x: 0), taken(2, x: 0.3, blur: 10)]))
    }

    @MainActor
    func testMapDropsReplacedPhotos() {
        let map = ScanMapScene()
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 16)).image { _ in }
        let photos = (0..<4).map { MapPhoto(id: $0, pose: pose(x: Float($0)), preview: picture) }
        map.update(points: [], photos: Array(photos[0..<3]), pose: pose())
        let old = map.photoNodes[1]
        map.update(points: [], photos: [photos[0], photos[2], photos[3]], pose: pose())
        XCTAssertNil(old.parent)
        XCTAssertEqual(map.photoNodes.map(\.simdPosition.x), [0, 2, 3])
    }

    func testRefusesBlurredPhotos() {
        var gate = CaptureGate()
        _ = gate.update(pose: pose(), time: 0, exposure: 0.02, focalLength: 1450)
        XCTAssertEqual(
            gate.update(pose: pose(turn: 0.1), time: 0.1, exposure: 0.02, focalLength: 1450), .tooFast)
    }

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
        let upright = simd_float4x4(simd_quatf(angle: -.pi / 2, axis: [0, 0, 1]))
        XCTAssertEqual(simd_distance(upright.portraitUp, [0, 1, 0]), 0, accuracy: 1e-5)
        XCTAssertEqual(simd_distance(upright.portraitRight, [1, 0, 0]), 0, accuracy: 1e-5)
        let axes = ScanMap.axes(of: upright)
        XCTAssertEqual(simd_distance(axes.right, [1, 0, 0]), 0, accuracy: 1e-5)
        XCTAssertEqual(simd_distance(axes.forward, [0, 0, -1]), 0, accuracy: 1e-5)
    }

    @MainActor
    func testMapFollowsThePhone() {
        let map = ScanMapScene()
        let view = SCNView(frame: CGRect(x: 0, y: 0, width: 200, height: 134))
        view.scene = map.scene
        view.pointOfView = map.camera
        map.update(points: [], photos: [], pose: pose())
        XCTAssertEqual(view.projectPoint(SCNVector3(0, 0, 0)).x, 100, accuracy: 1)
        XCTAssertEqual(view.projectPoint(SCNVector3(0, 0, 0)).y, 67, accuracy: 1)
        XCTAssertLessThan(view.projectPoint(SCNVector3(0, 0.3, -1)).y, 60, "higher is up")
        XCTAssertGreaterThan(view.projectPoint(SCNVector3(1, 0, 0)).x, 110)

        map.update(points: [], photos: [], pose: pose(x: 1))
        map.renderer(view, updateAtTime: 100)
        map.renderer(view, updateAtTime: 100.05)
        let early = map.camera.simdWorldPosition.x
        map.renderer(view, updateAtTime: 103)
        XCTAssertGreaterThan(early, 0.1)
        XCTAssertLessThan(early, 0.5)
        XCTAssertEqual(map.camera.simdWorldPosition.x, 1, accuracy: 0.01)
    }

    @MainActor
    func testPhonePassesThroughFloatingPhotos() {
        let red = UIGraphicsImageRenderer(size: CGSize(width: 12, height: 16)).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 12, height: 16))
        }
        func look(photoAhead ahead: Float) -> (dot: Int, photo: Int) {
            let map = ScanMapScene()
            var place = pose()
            place.columns.3 = [0, 0, -ahead, 1]
            map.update(points: [], photos: [MapPhoto(id: 1, pose: place, preview: red)], pose: pose())
            let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice())
            renderer.scene = map.scene
            renderer.pointOfView = map.camera
            let picture = renderer.snapshot(
                atTime: 0, with: CGSize(width: 200, height: 134), antialiasingMode: .none).cgImage!
            var pixels = [UInt8](repeating: 0, count: 200 * 134 * 4)
            let context = CGContext(
                data: &pixels, width: 200, height: 134, bitsPerComponent: 8, bytesPerRow: 800,
                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
            context?.draw(picture, in: CGRect(x: 0, y: 0, width: 200, height: 134))
            let photo = stride(from: 0, to: pixels.count, by: 4).map { Int(pixels[$0]) - Int(pixels[$0 + 1]) }.max()!
            return (Int(pixels[(67 * 200 + 100) * 4 + 1]), photo)
        }
        let ahead = look(photoAhead: 0.3), inside = look(photoAhead: 0), passed = look(photoAhead: -0.5)
        for view in [ahead, inside, passed] { XCTAssertGreaterThan(view.dot, 100, "the dot is never covered") }
        XCTAssertGreaterThan(ahead.photo, 150)
        XCTAssertGreaterThan(inside.photo, 150)
        XCTAssertLessThan(passed.photo, 40, "a photo fades once the phone is through")
    }

    func testPlaneOffsetIsFoldedIntoItsTransform() {
        let placed = ScanFile.Plane.placement(anchor: pose(x: 1), center: [0.5, 0, 0], rotation: .pi / 2)
        XCTAssertEqual(placed.position.x, 1.5, accuracy: 1e-5)
        XCTAssertEqual(placed.columns.0.z, -1, accuracy: 1e-5)
    }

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

    func testKeepsTheMostAccurateRecentLocation() throws {
        func fix(_ latitude: Double, accuracy: Double, age: Double = 0) -> CLLocation {
            CLLocation(
                coordinate: CLLocationCoordinate2D(latitude: latitude, longitude: 2), altitude: 30,
                horizontalAccuracy: accuracy, verticalAccuracy: -1, timestamp: Date(timeIntervalSinceNow: -age))
        }
        var place = PlaceFinder.better(nil, fix(1, accuracy: 5, age: 60), at: .zero)
        XCTAssertNil(place)
        for next in [fix(2, accuracy: 40), fix(3, accuracy: 6), fix(4, accuracy: 20), fix(5, accuracy: -1)] {
            place = PlaceFinder.better(place, next, at: [1, 2, 3])
        }
        XCTAssertEqual(place, ScanFile.Place(latitude: 3, longitude: 2, altitude: nil, accuracy: 6, x: 1, z: 3))
        XCTAssertEqual(place?.text, "3.00000, 2.00000 (±6 m)")
    }

    func testPutsTheWalkOnTheMap() throws {
        let frames = [0, 0.1, 10].map { (ahead: Float) -> ScanFile.Frame in
            var pose = matrix_identity_float4x4
            pose.columns.3 = [0, 0, -ahead, 1]
            return ScanFile.Frame(
                file: "1.jpg", width: 4, height: 3, fx: 1, fy: 1, cx: 1, cy: 1, time: 0, transform: pose.values)
        }
        var file = ScanFile(name: "Walk", device: "iPhone", frames: frames)
        XCTAssertNil(ScanPath(file))
        file.location = ScanFile.Place(latitude: 60, longitude: 20, altitude: nil, accuracy: 5, x: 0, z: 0)
        XCTAssertEqual(ScanPath(file)?.spots.count, 0)
        file.north = 90
        let path = try XCTUnwrap(ScanPath(file))
        XCTAssertEqual(path.spots.count, 2)
        XCTAssertEqual(path.spots[1].latitude, 60, accuracy: 1e-6)
        XCTAssertEqual(path.spots[1].longitude, 20 + 10 / 55_660, accuracy: 1e-6)
    }

    func testFindsNorthFromTheCompass() throws {
        var estimate = NorthEstimate()
        for step in 0..<30 {
            let heading = Float(step) * 0.2
            let bearing = heading + .pi / 2
            estimate.add(forward: [sin(heading), 0, -cos(heading)], north: cos(bearing), east: sin(bearing))
        }
        XCTAssertEqual(try XCTUnwrap(estimate.degrees), 90, accuracy: 0.1)

        var disturbed = NorthEstimate()
        for step in 0..<30 { disturbed.add(forward: [0, 0, -1], north: cos(Float(step)), east: sin(Float(step))) }
        XCTAssertNil(disturbed.degrees)
    }

    func testExportZipsTheScan() async throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("{}".utf8).write(to: folder.appending(path: "scan.json"))
        let scan = Scan(folder: folder, name: "Test", date: .now, photoCount: 0, surfaceCount: 0, firstPhoto: nil)
        let zip = try await ScanLibrary.export(scan)
        XCTAssertEqual(try Data(contentsOf: zip).prefix(2), Data("PK".utf8))
    }

    func testPointsSurviveSaving() {
        let points = [MapPoint(position: [1.5, -2, 0.25], color: [1, 0, 0.2]), MapPoint(position: .zero, color: .one)]
        let read = PointFile.decode(PointFile.encode(points))
        XCTAssertEqual(read.map(\.position), points.map(\.position))
        XCTAssertEqual(read[0].color.z, 0.2, accuracy: 0.003)
        XCTAssertTrue(PointFile.decode(Data("nonsense".utf8)).isEmpty)
    }

    func testPaintsSurfacesFromPhotos() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(
            at: folder.appending(path: "images"), withIntermediateDirectories: true)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let photo = UIGraphicsImageRenderer(size: CGSize(width: 400, height: 300), format: format).image { context in
            UIColor.red.setFill()
            context.fill(CGRect(x: 0, y: 0, width: 200, height: 300))
            UIColor.blue.setFill()
            context.fill(CGRect(x: 200, y: 0, width: 200, height: 300))
        }
        try XCTUnwrap(photo.jpegData(compressionQuality: 1)).write(to: folder.appending(path: "images/1.jpg"))
        let frame = ScanFile.Frame(
            file: "1.jpg", width: 400, height: 300, fx: 400, fy: 400, cx: 200, cy: 150, time: 0,
            transform: matrix_identity_float4x4.values)
        var wall = simd_float4x4(simd_quatf(angle: .pi / 2, axis: [1, 0, 0]))
        wall.columns.3 = [0, 0, -2, 1]
        let plane = ScanFile.Plane(
            alignment: "vertical", classification: "wall", width: 4, length: 1, transform: wall.values)

        let picture = try XCTUnwrap(PlanePainter(folder: folder, frames: [frame], planes: [plane]).paint(plane))
        let bytes = try XCTUnwrap(picture.dataProvider?.data) as Data
        func pixel(_ x: Double) -> [UInt8] {
            let start = picture.height / 2 * picture.bytesPerRow + Int(x * Double(picture.width)) * 4
            return Array(bytes[start..<start + 4])
        }
        XCTAssertGreaterThan(pixel(0.4)[0], 200, "left is red")
        XCTAssertLessThan(pixel(0.4)[2], 60)
        XCTAssertGreaterThan(pixel(0.6)[2], 200, "right is blue")
        XCTAssertEqual(pixel(0.05)[3], 0, "no photo saw the edge")

        var tableTop = wall
        tableTop.columns.3 = [0.5, 0, -1, 1]
        let table = ScanFile.Plane(
            alignment: "horizontal", classification: "table", width: 1, length: 1, transform: tableTop.values)
        let behind = try XCTUnwrap(
            PlanePainter(folder: folder, frames: [frame], planes: [plane, table]).paint(plane))
        let left = try XCTUnwrap(behind.dataProvider?.data) as Data
        let middle = behind.height / 2 * behind.bytesPerRow
        XCTAssertEqual(left[middle + Int(0.65 * Double(behind.width)) * 4 + 3], 0, "the table is in the way")
        XCTAssertEqual(left[middle + Int(0.35 * Double(behind.width)) * 4 + 3], 255)
    }

    private func reliefFrame(turn: Float = 0) -> ScanFile.Frame {
        ScanFile.Frame(
            file: "1.jpg", width: 400, height: 300, fx: 400, fy: 400, cx: 200, cy: 150, time: 0,
            transform: pose(turn: turn).values)
    }

    func testMakesASurfaceWithoutPlanesOrPoints() throws {
        let relief = try XCTUnwrap(PhotoRelief.make(frames: [reliefFrame()], planes: [], points: []).first)
        XCTAssertEqual(relief.triangles.count, PhotoRelief.columns * PhotoRelief.rows * 6)
        let corners = relief.triangles.prefix(3).map { relief.positions[Int($0)] }
        XCTAssertGreaterThan(simd_cross(corners[1] - corners[0], corners[2] - corners[0]).z, 0, "faces the camera")
        XCTAssertLessThan(relief.positions[0].x, 0)
        XCTAssertGreaterThan(relief.positions[0].y, 0)
    }

    func testReliefFollowsPointsAndLeavesPlanesAlone() throws {
        let points = (0..<100).map { SIMD3<Float>(Float($0 % 10) * 0.2 - 0.9, Float($0 / 10) * 0.2 - 0.9, -4) }
        let relief = try XCTUnwrap(PhotoRelief.make(frames: [reliefFrame()], planes: [], points: points).first)
        for position in relief.positions { XCTAssertEqual(position.z, -4, accuracy: 0.01) }

        var wall = simd_float4x4(simd_quatf(angle: .pi / 2, axis: [1, 0, 0]))
        wall.columns.3 = [0, 0, -4, 1]
        let plane = ScanFile.Plane(
            alignment: "vertical", classification: "wall", width: 9, length: 9, transform: wall.values)
        XCTAssertTrue(PhotoRelief.make(frames: [reliefFrame()], planes: [plane], points: points).isEmpty)
        XCTAssertEqual(
            PhotoRelief.make(frames: [reliefFrame(), reliefFrame()], planes: [], points: points).count, 1,
            "the same view is only shown once")
    }

    func testFindsWallsAndFloorFromPoints() throws {
        var points: [SIMD3<Float>] = []
        func noise() -> Float { .random(in: -0.03...0.03) }
        for _ in 0..<400 {
            points.append([.random(in: -2...2), -1.4 + noise(), .random(in: -1.8...1.8)])
            points.append([.random(in: -2...2), .random(in: -1.2...1), -1.8 + noise()])
            points.append([-2 + noise(), .random(in: -1.2...1), .random(in: -1.8...1.8)])
        }
        for _ in 0..<150 { points.append(.random(in: -2...2)) }
        let planes = PlaneFinder.find(in: points, eyes: [[0.5, 0, 0.5]])
        XCTAssertEqual(planes.count, 3)
        let floor = try XCTUnwrap(planes.first { $0.classification == "floor" })
        let floorPlace = try XCTUnwrap(simd_float4x4(values: floor.transform))
        XCTAssertEqual(floorPlace.position.y, -1.4, accuracy: 0.02)
        XCTAssertEqual(max(floor.width, floor.length), 4, accuracy: 0.3)
        XCTAssertEqual(min(floor.width, floor.length), 3.6, accuracy: 0.3)
        let walls = planes.filter { $0.classification == "wall" }
        XCTAssertEqual(walls.count, 2)
        for wall in walls {
            let place = try XCTUnwrap(simd_float4x4(values: wall.transform))
            let normal = SIMD3(place.columns.1.x, place.columns.1.y, place.columns.1.z)
            XCTAssertGreaterThan(simd_dot(normal, SIMD3(0.5, 0, 0.5) - place.position), 0, "faces the room")
            XCTAssertEqual(place.determinant, 1, accuracy: 0.001)
            XCTAssertEqual(place.position.y - wall.length / 2, -1.4, accuracy: 0.05, "stands on the floor")
            XCTAssertGreaterThan(max(abs(normal.x), abs(normal.z)), 0.998)
        }
    }

    func testFindsNoPlanesInScatteredPoints() {
        let points = (0..<800).map { _ in SIMD3<Float>.random(in: -2...2) }
        XCTAssertTrue(PlaneFinder.find(in: points, eyes: [.zero]).isEmpty)
    }

    @MainActor
    func testMeasuresDepthFromOverlappingPhotos() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        _ = try SampleRoom.photograph(into: folder)
        let file = try JSONDecoder().decode(
            ScanFile.self, from: Data(contentsOf: folder.appending(path: "scan.json")))
        let clock = ContinuousClock()
        var maps: [String: DepthMap] = [:]
        let time = clock.measure {
            maps = PhotoDepth.maps(folder: folder, frames: file.frames, for: PhotoDepth.spread(file.frames))
        }
        let points = PhotoDepth.points(maps)
        let places = file.planes.compactMap { simd_float4x4(values: $0.transform)?.inverse }
        let errors = points.map { point in
            places.map { abs(($0 * SIMD4(point, 1)).y) }.min()!
        }.sorted()
        print("DEPTH \(maps.count) maps in \(time), \(points.count) points, median error \(errors[errors.count / 2]) m,"
            + " 90% \(errors[errors.count * 9 / 10]) m")
        XCTAssertGreaterThan(points.count, maps.count * 300)
        XCTAssertLessThan(errors[errors.count / 2], 0.05)
    }

    @MainActor
    func testGrowsALiveMeshWhileScanning() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        _ = try SampleRoom.photograph(into: folder)
        let file = try JSONDecoder().decode(
            ScanFile.self, from: Data(contentsOf: folder.appending(path: "scan.json")))
        let places = file.planes.compactMap { simd_float4x4(values: $0.transform)?.inverse }
        var surface = LiveSurface()
        var meshes: [SIMD3<Int32>: LiveVolume.Mesh] = [:]
        var times: [Duration] = []
        for frame in file.frames {
            let pose = try XCTUnwrap(simd_float4x4(values: frame.transform))
            let image = try XCTUnwrap(PlanePainter.shrunk(folder.appending(path: "images/\(frame.file)"), side: 160))
            surface.remember(try XCTUnwrap(PhotoDepth.picture(image, PhotoDepth.small(frame, pose))))
            var changed: [SIMD3<Int32>: LiveVolume.Mesh] = [:]
            times.append(ContinuousClock().measure { changed = surface.grow(planes: []) })
            meshes.merge(changed) { $1 }
        }
        let world = SCNNode()
        var errors: [Float] = []
        for mesh in meshes.values {
            if let node = LiveMesh.node(mesh) { world.addChildNode(node) }
            for index in Set(mesh.triangles) {
                let point = SIMD4(mesh.positions[Int(index)], 1)
                errors.append(places.map { abs(($0 * point).y) }.min()!)
            }
        }
        errors.sort()
        XCTAssertGreaterThan(world.childNodes.count, 5)
        XCTAssertLessThan(errors[errors.count / 2], 0.06)
        print("LIVE \(world.childNodes.count) pieces, slowest \(times.max()!), median error \(errors[errors.count / 2]) m")

        let scene = SCNScene()
        scene.background.contents = UIColor.darkGray
        scene.rootNode.addChildNode(world)
        let mesh = LiveMesh()
        mesh.show(CoverageGrid(), projection: simd_float4x4(diagonal: [2.5, 1.2, 1, 1]))
        let camera = SCNNode()
        camera.camera = SCNCamera()
        camera.camera?.fieldOfView = 80
        camera.camera?.zNear = 0.05
        camera.simdTransform = simd_float4x4(values: file.frames[file.frames.count / 2].transform)!
            * simd_float4x4(simd_quatf(angle: .pi / 2, axis: [0, 0, 1]))
        camera.addChildNode(mesh.tint)
        scene.rootNode.addChildNode(camera)
        let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice())
        renderer.scene = scene
        renderer.pointOfView = camera
        let picture = renderer.snapshot(
            atTime: 0, with: CGSize(width: 480, height: 1000), antialiasingMode: .multisampling4X)
        try save("live-mesh", picture)
    }

    func testOnlyTheSharpestMomentIsKept() {
        var gate = CaptureGate()
        XCTAssertTrue(gate.isSharp(10, at: 0))
        XCTAssertFalse(gate.isSharp(5, at: 0.1), "shaken")
        XCTAssertTrue(gate.isSharp(9, at: 0.2))
        XCTAssertFalse(gate.isSharp(5, at: 0.4))
        XCTAssertTrue(gate.isSharp(5, at: 0.8), "a plainer place is not a shake")
    }

    func testDetailDropsWhenThePictureIsSmeared() {
        let width = 480, height = 360
        var sharp: [UInt8] = []
        for y in 0..<height {
            for x in 0..<width {
                let square = x / 5 + y / 5
                sharp.append(square % 2 == 0 ? 40 : 200)
            }
        }
        var smeared = sharp
        for i in 0..<(sharp.count - 6) {
            var sum = 0
            for step in 0..<6 { sum += Int(sharp[i + step]) }
            smeared[i] = UInt8(sum / 6)
        }
        let clear = PhotoWriter.detail(sharp, width: width, height: height, row: width)
        let blurred = PhotoWriter.detail(smeared, width: width, height: height, row: width)
        XCTAssertLessThan(blurred, clear * 0.7)
    }

    func testShutterSlowsDownOnlyInTheDark() {
        XCTAssertEqual(CaptureSession.exposureTimescale(now: nil, sensitivity: 1), 250)
        XCTAssertEqual(CaptureSession.exposureTimescale(now: 250, sensitivity: 0.5), 250)
        XCTAssertEqual(CaptureSession.exposureTimescale(now: 250, sensitivity: 0.8), 100)
        XCTAssertEqual(CaptureSession.exposureTimescale(now: 100, sensitivity: 0.5), 100)
        XCTAssertEqual(CaptureSession.exposureTimescale(now: 100, sensitivity: 0.1), 250)
    }

    func testFarThingsAreNotTrusted() {
        func far(_ depth: Float) -> DepthMap {
            let frame = ScanFile.Frame(
                file: "", width: 640, height: 480, fx: 480, fy: 480, cx: 320, cy: 240, time: 0, transform: [])
            let count = DepthMap.width * 120
            return DepthMap(
                view: PhotoDepth.small(frame, pose()), height: 120,
                depths: [Float](repeating: depth, count: count), isSure: [Bool](repeating: false, count: count))
        }
        XCTAssertTrue(PhotoDepth.check(far(4), against: [far(4)]).isSure.allSatisfy { $0 })
        XCTAssertFalse(PhotoDepth.check(far(40), against: [far(40)]).isSure.contains(true), "sky")
    }

    func testDepthMustAgreeWithTrackedPoints() {
        let frame = ScanFile.Frame(
            file: "", width: 640, height: 480, fx: 480, fy: 480, cx: 320, cy: 240, time: 0, transform: [])
        let count = DepthMap.width * 120
        let map = DepthMap(
            view: PhotoDepth.small(frame, pose()), height: 120,
            depths: [Float](repeating: 1.2, count: count), isSure: [Bool](repeating: true, count: count))
        func points(_ depth: Float) -> [SIMD3<Float>] { (0..<10).map { [Float($0) * 0.03 - 0.15, 0, -depth] } }
        XCTAssertTrue(map.agreeing(with: points(1.15)).isSure.contains(true))
        XCTAssertFalse(map.agreeing(with: points(0.6)).isSure.contains(true), "drawn far behind the real points")
        XCTAssertTrue(map.agreeing(with: Array(points(0.6).prefix(3))).isSure.contains(true), "too few to tell")
    }

    func testLiveMeshCorrectsItself() throws {
        func wall(at depth: Float) -> DepthMap {
            let frame = ScanFile.Frame(
                file: "", width: 640, height: 480, fx: 480, fy: 480, cx: 320, cy: 240, time: 0, transform: [])
            let count = DepthMap.width * 120
            return DepthMap(
                view: PhotoDepth.small(frame, pose()), height: 120,
                depths: [Float](repeating: depth, count: count), isSure: [Bool](repeating: true, count: count))
        }
        var volume = LiveVolume()
        var meshes: [SIMD3<Int32>: LiveVolume.Mesh] = [:]
        func depths() -> [Float] { meshes.values.flatMap { mesh in mesh.triangles.map { -mesh.positions[Int($0)].z } } }
        for _ in 0..<2 { meshes.merge(volume.add(wall(at: 1.2), planes: [])) { $1 } }
        XCTAssertEqual(try XCTUnwrap(depths().max()), 1.2, accuracy: 0.01)
        for _ in 0..<20 { meshes.merge(volume.add(wall(at: 2), planes: [])) { $1 } }
        XCTAssertEqual(try XCTUnwrap(depths().min()), 2, accuracy: 0.02, "the wrong wall is gone")
        XCTAssertGreaterThan(depths().count, 60)
    }

    func testLiveTrianglesAreLargeOnFlatAreasAndSmallOnDetail() throws {
        let frame = ScanFile.Frame(
            file: "", width: 640, height: 480, fx: 480, fy: 480, cx: 320, cy: 240, time: 0, transform: [])
        let width = DepthMap.width, height = 120
        var depths = [Float](repeating: 2, count: width * height)
        var isSure = [Bool](repeating: true, count: width * height)
        for y in 0..<height {
            for x in (width / 2)..<width {
                let wave: Float = sin(Float(x) * 0.5) * sin(Float(y) * 0.5)
                depths[y * width + x] = 2 + 0.12 * wave
            }
        }
        for y in 0..<30 {
            for x in 0..<width { isSure[y * width + x] = false }
        }
        let map = DepthMap(view: PhotoDepth.small(frame, pose()), height: height, depths: depths, isSure: isSure)
        var volume = LiveVolume()
        var meshes: [SIMD3<Int32>: LiveVolume.Mesh] = [:]
        for _ in 0..<3 { meshes.merge(volume.add(map, planes: [])) { $1 } }

        var flat = 0, detailed = 0
        var flatArea: Float = 0
        var highest: Float = -10
        for mesh in meshes.values {
            for at in stride(from: 0, to: mesh.triangles.count, by: 3) {
                let a = mesh.positions[Int(mesh.triangles[at])]
                let b = mesh.positions[Int(mesh.triangles[at + 1])]
                let c = mesh.positions[Int(mesh.triangles[at + 2])]
                highest = max(highest, a.y, b.y, c.y)
                if max(a.x, b.x, c.x) < -0.1 {
                    flat += 1
                    flatArea += simd_length(simd_cross(b - a, c - a)) / 2
                } else if min(a.x, b.x, c.x) > 0.1 {
                    detailed += 1
                }
            }
        }
        XCTAssertGreaterThan(flat, 10)
        XCTAssertGreaterThan(detailed, flat * 4)
        XCTAssertGreaterThan(flatArea, 1.2, "no holes in the flat half")
        XCTAssertLessThan(highest, 0.6, "nothing where the depth is unsure")
    }

    @MainActor
    func testDrawsRealScans() throws {
        guard let path = ProcessInfo.processInfo.environment["SCANS"] else { throw XCTSkip("no real scans given") }
        let folders = try FileManager.default.contentsOfDirectory(
            at: URL(filePath: path), includingPropertiesForKeys: nil)
        for folder in folders where FileManager.default.fileExists(atPath: folder.appending(path: "scan.json").path()) {
            let name = folder.lastPathComponent
            let world = WorldScene(folder: folder)
            let loaded = expectation(description: name)
            let start = ContinuousClock.now
            Task { await world.load(); loaded.fulfill() }
            wait(for: [loaded], timeout: 300)
            print("REAL \(name): \(world.surfaces.childNodes.count) parts in \(ContinuousClock.now - start)")
            let renderer = SCNRenderer(device: MTLCreateSystemDefaultDevice())
            renderer.scene = world.scene
            let start3D = world.camera.simdPosition - world.middle
            for (view, turn) in [("start", Float(0)), ("side", 0.8), ("close", 0)] {
                let offset = simd_quatf(angle: turn, axis: [0, 1, 0]).act(start3D) * (view == "close" ? 0.4 : 1)
                world.camera.simdPosition = world.middle + offset
                world.camera.simdLook(at: world.middle)
                renderer.pointOfView = world.camera
                let size = CGSize(width: 900, height: 1200)
                try save("real-\(name)-\(view)", renderer.snapshot(
                    atTime: 0, with: size, antialiasingMode: .multisampling4X))
            }
        }
    }

    func testDropsPhotosFromBeforeAPositionJump() {
        func walk(_ places: [Float], every seconds: Double) -> [ScanFile.Frame] {
            places.enumerated().map { index, place in
                ScanFile.Frame(
                    file: "\(index).jpg", width: 400, height: 300, fx: 400, fy: 400, cx: 200, cy: 150,
                    time: Double(index) * seconds, transform: pose(x: place).values)
            }
        }
        let first = (0..<10).map { Float($0) * 0.15 }
        let second = (0..<20).map { Float($0) * 0.15 + 8 }
        let kept = PhotoDepth.withoutJumps(walk(first + second, every: 0.4))
        XCTAssertEqual(kept.count, 20)
        XCTAssertEqual(kept.first?.file, "10.jpg")
        let ride = walk((0..<30).map { Float($0) * 1.8 }, every: 0.33)
        XCTAssertEqual(PhotoDepth.withoutJumps(ride).count, 30, "fast is not a jump")
    }

    func testFocusesOnceAndHolds() {
        var focus = FocusKeeper()
        func focuses(_ depth: Float, _ detail: Float, _ time: Double) -> Bool {
            focus.shouldFocus(depth: depth, detail: detail, isAdjusting: false, at: time)
        }
        XCTAssertTrue(focuses(3, 1, 0), "focus at the start")
        for step in 1..<100 { XCTAssertFalse(focuses(step % 2 == 0 ? 3 : 6, 0.8, Double(step) * 0.15), "hold") }
        XCTAssertFalse(focuses(0.6, 1, 20), "a moment is not enough")
        XCTAssertTrue(focuses(0.6, 1, 21), "much closer")
        XCTAssertFalse(focuses(0.6, 1, 22))
        XCTAssertFalse(focuses(0.6, 0.1, 25))
        XCTAssertTrue(focuses(0.6, 0.1, 26), "went soft")
        focus.askAgain(at: 26.1)
        XCTAssertFalse(focuses(0.6, 0.1, 26.1), "no endless searching")
        focus.ask()
        XCTAssertTrue(focuses(0.6, 0.1, 26.2), "tapped")
        XCTAssertFalse(focus.isTakingLong(at: 27))
        XCTAssertTrue(focus.isTakingLong(at: 28))
    }

    func testNoticesTurningOnTheSpot() {
        var turning: [Coverage.Photo] = []
        var walking: [Coverage.Photo] = []
        for i in 0..<12 {
            let share = Float(i) * 0.1
            turning.append(Coverage.Photo(reliefFrame(), pose: pose(turn: share)))
            walking.append(Coverage.Photo(reliefFrame(), pose: pose(x: share, turn: share)))
        }
        XCTAssertTrue(CaptureGate.isOnlyTurning(turning))
        XCTAssertFalse(CaptureGate.isOnlyTurning(walking))
    }

    @MainActor
    func testPreviewIsNeverEmpty() throws {
        for (name, findsPoints) in [("world-points-only", true), ("world-photos-only", false)] {
            let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
            _ = try SampleRoom.photograph(into: folder, findsPlanes: false, findsPoints: findsPoints)
            let scan = Scan(folder: folder, name: name, date: .now, photoCount: 7, surfaceCount: 0, firstPhoto: nil)
            let world = WorldScene(folder: folder)
            let loaded = expectation(description: name)
            Task { await world.load(); loaded.fulfill() }
            wait(for: [loaded], timeout: 60)
            XCTAssertGreaterThan(world.surfaces.childNodes.count, 1)
            let saved = try Data(contentsOf: folder.appending(path: ScanFile.surfacesName))
            XCTAssertFalse(try JSONDecoder().decode([ScanFile.Plane].self, from: saved).isEmpty)
            try draw(name, NavigationStack { WorldView(scan: scan) }, wait: 6)
        }
    }

    @MainActor
    func testDrawsTheWorldPreview() throws {
        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        let points = try SampleRoom.photograph(into: folder)
        let scan = Scan(folder: folder, name: "Room", date: .now, photoCount: 32, surfaceCount: 4, firstPhoto: nil)
        XCTAssertGreaterThan(points, 1000)

        let world = WorldScene(folder: folder)
        let loaded = expectation(description: "loaded")
        Task { await world.load(); loaded.fulfill() }
        wait(for: [loaded], timeout: 60)
        XCTAssertGreaterThanOrEqual(world.surfaces.childNodes.count, 4)
        XCTAssertFalse(world.isLoading)
        XCTAssertTrue(world.photos.childNodes.isEmpty, "photos only load when asked for")

        try draw("world", NavigationStack { WorldView(scan: scan) }, wait: 12)
    }

    func testPointsNeedSixSightings() {
        var cloud = PointCloud()
        let spot = SIMD3<Float>(1.02, 0.02, -2.02)
        for _ in 0..<4 { XCTAssertTrue(cloud.newPoints(in: [spot]).isEmpty) }
        XCTAssertTrue(cloud.newPoints(in: [spot, spot]).isEmpty, "one frame counts once")
        XCTAssertEqual(cloud.newPoints(in: [spot]), [spot])
        XCTAssertTrue(cloud.newPoints(in: [spot]).isEmpty, "already there")
    }

    func testRemovesStraysAndPointsOnSurfaces() {
        func point(_ x: Float, _ y: Float) -> MapPoint { MapPoint(position: [x, y, 0], color: .one) }
        let group = (0..<6).map { point(Float($0) * 0.02, 1) }
        XCTAssertEqual(PointCloud.withoutStrays(group + [point(3, 1)]).count, 6)
        let floor = ScanFile.Plane(
            alignment: "horizontal", classification: "floor", width: 2, length: 2,
            transform: matrix_identity_float4x4.values)
        let left = PointCloud.off([floor], [point(0, 0.03), point(0, 0.3), point(1.5, 0)])
        XCTAssertEqual(left.map(\.position), [[0, 0.3, 0], [1.5, 0, 0]])
    }

    @MainActor
    func testStaysFastWith500Photos() throws {
        let clock = ContinuousClock()
        let map = ScanMapScene()
        let picture = UIGraphicsImageRenderer(size: CGSize(width: 120, height: 160)).image { _ in }
        var points: [MapPoint] = []
        var photos: [MapPhoto] = []
        var slowest = Duration.zero
        for i in 0..<500 {
            photos.append(MapPhoto(id: i, pose: pose(x: Float(i) * 0.05), preview: picture))
            points += (0..<40).map { MapPoint(position: [Float(i), Float($0), 0], color: .one) }
            slowest = max(slowest, clock.measure { map.update(points: points, photos: photos, pose: photos[i].pose) })
        }
        XCTAssertEqual(map.photoNodes.filter { !$0.isHidden }.count, 100)
        XCTAssertLessThan(map.scene.rootNode.childNodes.count - 500, 25)
        XCTAssertFalse(map.photoNodes[499].isHidden)
        XCTAssertTrue(map.photoNodes[0].isHidden)

        let seen = (0..<500).map { photo(x: Float($0) * 0.05) }
        let coverage = clock.measure {
            for i in 0..<288 { _ = Coverage.isCovered([0, Float(i), 9], from: .zero, by: seen) }
        }

        let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        _ = try SampleRoom.photograph(into: folder, copies: 16)
        let world = WorldScene(folder: folder)
        let loaded = expectation(description: "loaded")
        let start = clock.now
        Task { await world.load(); loaded.fulfill() }
        wait(for: [loaded], timeout: 60)
        print("SPEED mini map \(slowest), coverage \(coverage), preview of 512 photos \(clock.now - start)")
        XCTAssertGreaterThanOrEqual(world.surfaces.childNodes.count, 4)

        world.showsPhotos = true
        let shown = expectation(for: NSPredicate { _, _ in world.photos.childNodes.count == 128 }, evaluatedWith: nil)
        wait(for: [shown], timeout: 60)
    }

    @MainActor
    func testDrawsTheCaptureScreen() throws {
        var random = SystemRandomNumberGenerator()
        func number(_ range: ClosedRange<Float>) -> Float { .random(in: range, using: &random) }
        let books: [SIMD3<Float>] = [[0.9, 0.9, 0.88], [0.9, 0.3, 0.12], [0.35, 0.6, 0.75], [0.85, 0.75, 0.3], [0.5, 0.5, 0.5]]
        var points: [MapPoint] = []
        for i in 0..<1500 {
            let shelf: Float = [-0.9, -0.4, 0.1, 0.6][i % 4]
            let position: SIMD3<Float> = switch i % 5 {
            case 0, 1: [number(-2...2), shelf + number(0...0.3), -1.9 + number(-0.15...0.15)]
            case 2: [1.9 + number(-0.15...0.15), shelf + number(0...0.3), number(-1.9...1.5)]
            case 3: [number(-1.4...0.2), -0.6 + number(0...0.15), number(-1.2...(-0.3))]
            default: [number(-2.2...2.2), number(-1.3...0.8), number(-2...2)]
            }
            let color = i % 5 == 3 ? SIMD3<Float>(0.72, 0.5, 0.3) : books.randomElement(using: &random)!
            points.append(MapPoint(position: position, color: color * number(0.75...1)))
        }
        func shelfPhoto(_ seed: Int) -> UIImage {
            UIGraphicsImageRenderer(size: CGSize(width: 60, height: 80)).image { context in
                UIColor(white: 0.2, alpha: 1).setFill()
                context.fill(CGRect(x: 0, y: 0, width: 60, height: 80))
                for i in 0..<18 {
                    let color = books[(i * 3 + seed) % books.count]
                    UIColor(red: CGFloat(color.x), green: CGFloat(color.y), blue: CGFloat(color.z), alpha: 1).setFill()
                    context.fill(CGRect(x: i % 6 * 10 + 1, y: i / 6 * 27 + 5 + (i * seed) % 7, width: 8, height: 18))
                }
                UIColor(red: 0.88, green: 0.28, blue: 0.1, alpha: 1).setFill()
                for y in [0, 27, 54, 77] { context.fill(CGRect(x: 0, y: y, width: 60, height: 4)) }
            }
        }
        let preview = shelfPhoto(1)
        let spots: [(x: Float, y: Float, z: Float, turn: Float)] = [
            (-0.3, 0.1, -1.7, 0), (-0.1, 0.1, -1.7, 0.05), (0.1, 0.15, -1.65, 0), (-0.5, 0, -1.1, 0.1),
            (-1.2, 0, -0.4, 0.05), (-1.0, 0.05, -0.4, 0), (-0.4, 0, -0.5, 0), (0, 0, 0.5, 0),
            (0.6, 0.2, 0.8, -0.2), (1.2, 0.7, 1.0, -0.4), (1.35, 0.8, 1.05, -0.35), (1.7, 0.3, 0.6, 0.1),
            (1.9, 0.3, 0.9, -0.5), (-0.8, 0, 0.8, 0), (-0.7, 0, 1.15, 0.05), (-0.6, 0.1, 1.45, 0),
        ]
        let photos = spots.enumerated().map { index, spot -> MapPhoto in
            var photo = pose(turn: spot.turn)
            photo.columns.3 = [spot.x, spot.y, spot.z, 1]
            return MapPhoto(id: index, pose: photo, preview: shelfPhoto(index))
        }
        var grid = CoverageGrid()
        for i in grid.covered.indices {
            grid.covered[i] = i % CoverageGrid.columns < 5 + i / CoverageGrid.columns / 4
        }

        try draw("capture-start", photoCount: 0, isRunning: false, hint: "Tap the button, then walk slowly",
                 map: ScanMap(points: [], photos: [], pose: pose()), preview: nil, grid: nil)
        try draw("capture-running", photoCount: 66, isRunning: true, hint: "Move slower", gps: "GPS ±5 m",
                 map: ScanMap(points: points, photos: photos, pose: pose()), preview: preview, grid: grid)
    }

    @MainActor
    func testDrawsTheOtherScreens() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let library = ScanLibrary(root: root)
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
                planes: Array(repeating: plane, count: planes),
                location: ScanFile.Place(latitude: 48.8584, longitude: 2.2945, altitude: nil, accuracy: 5, x: 0, z: 0))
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
        _ name: String, photoCount: Int, isRunning: Bool, hint: String?, gps: String? = nil, map: ScanMap,
        preview: UIImage?, grid: CoverageGrid?
    ) throws {
        let screen = ZStack {
            LinearGradient(colors: [.brown, .gray], startPoint: .top, endPoint: .bottom).ignoresSafeArea()
            if let picture = grid.flatMap(LiveMesh.picture) {
                Image(uiImage: UIImage(cgImage: picture)).resizable().ignoresSafeArea()
            }
            CaptureControls(
                mode: .auto, isRunning: isRunning, hint: hint, gps: gps, photoCount: photoCount,
                lastPreview: preview, map: map, select: { _ in }, shutter: {}, close: {}, finish: {})
        }
        try draw(name, screen)
    }

    @MainActor
    private func draw(_ name: String, _ screen: some View, wait: Double = 1) throws {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.first as? UIWindowScene)
        let window = UIWindow(windowScene: scene)
        window.rootViewController = UIHostingController(rootView: screen.preferredColorScheme(.dark))
        window.overrideUserInterfaceStyle = .dark
        window.makeKeyAndVisible()
        RunLoop.main.run(until: .now + wait)
        for map in Self.sceneViews(in: window) {
            let picture = UIImageView(image: map.snapshot())
            picture.frame = map.bounds
            map.addSubview(picture)
        }
        let image = UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: true)
        }
        window.isHidden = true
        try save(name, image)
    }

    private func save(_ name: String, _ image: UIImage) throws {
        let data = try XCTUnwrap(image.pngData())
        let folder = URL(filePath: #filePath).deletingLastPathComponent().appending(path: "../build/screens")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appending(path: "\(name).png"))
    }

    @MainActor
    private static func sceneViews(in view: UIView) -> [SCNView] {
        view.subviews.flatMap { ($0 as? SCNView).map { [$0] } ?? sceneViews(in: $0) }
    }
}
