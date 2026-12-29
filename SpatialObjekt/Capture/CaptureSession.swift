import ARKit
import AVFoundation
import Combine
import UIKit

struct MapPoint {
    var position: SIMD3<Float>
    var color: SIMD3<Float>
}

struct MapPhoto: Identifiable {
    let id: Int
    var pose: simd_float4x4
    var preview: UIImage
}

final class CaptureSession: NSObject, ObservableObject, ARSessionDelegate {
    enum Mode: String, CaseIterable {
        case auto = "Auto"
        case manual = "Manual"
    }

    static let maximumPhotos = 500
    static let photosForMesh = 12
    private static let tooClose: Float = 0.35

    let session = ARSession()
    let mesh = LiveMesh()

    @Published var mode = Mode.auto
    @Published private(set) var isRunning = false
    @Published private(set) var hint: String? = "Starting camera"
    @Published private(set) var photoCount = 0
    @Published private(set) var photos: [MapPhoto] = []
    @Published private(set) var cloud = PointCloud()
    @Published private(set) var pose = matrix_identity_float4x4
    @Published private(set) var coverage = CoverageGrid()
    @Published private(set) var gps: String?
    @Published private(set) var pictureShape: CGFloat = 3 / 4
    @Published var error: String?

    var viewSize = CGSize.zero

    private let folder: URL
    private var file: ScanFile
    private var gate = CaptureGate()
    private let writer = PhotoWriter()
    private let places = PlaceFinder()
    private let compass = Compass()
    private var coveragePhotos: [Coverage.Photo] = []
    private let coverageQueue = DispatchQueue(label: "Coverage", qos: .utility)
    private var isUpdatingCoverage = false
    private var lastRefresh: TimeInterval = 0
    private var manualRequested = false
    private var exposureTimescale: CMTimeScale?
    private var focus = FocusKeeper()
    private var isFocusing = false
    private var nextNumber = 1
    private var replacedFiles: [String] = []
    private var planes: [UUID: ARPlaneAnchor] = [:]

    init(folder: URL, name: String) {
        self.folder = folder
        file = ScanFile(name: name, device: UIDevice.current.model)
        super.init()
        session.delegate = self
    }

    func start() {
        guard ARWorldTrackingConfiguration.isSupported else {
            error = "This device can't track its position, so it can't scan."
            return
        }
        do {
            try FileManager.default.createDirectory(
                at: folder.appending(path: "images"), withIntermediateDirectories: true)
        } catch {
            self.error = "Can't create the scan folder. \(error.localizedDescription)"
            return
        }
        let configuration = ARWorldTrackingConfiguration()
        configuration.planeDetection = [.horizontal, .vertical]
        let formats = ARWorldTrackingConfiguration.supportedVideoFormats
        if let sharpest = formats.max(by: {
            $0.imageResolution.width * $0.imageResolution.height
                < $1.imageResolution.width * $1.imageResolution.height
        }) {
            configuration.videoFormat = sharpest
            pictureShape = sharpest.imageResolution.height / sharpest.imageResolution.width
        }
        session.run(configuration)
        places.onAllowed = { [compass] in compass.start() }
        places.start()
        UIApplication.shared.isIdleTimerDisabled = true
    }

    func shutter() {
        switch mode {
        case .auto:
            isRunning.toggle()
            if isRunning { refocus() }
        case .manual: manualRequested = true
        }
    }

    func select(_ mode: Mode) {
        self.mode = mode
        isRunning = false
        manualRequested = false
    }

    func finish(completion: @escaping () -> Void) {
        isRunning = false
        stop()
        save { [self] in
            if error == nil { completion() }
        }
    }

    func discard(completion: @escaping () -> Void) {
        stop()
        writer.whenIdle { [folder] in
            try? FileManager.default.removeItem(at: folder)
            completion()
        }
    }

    private func stop() {
        session.pause()
        places.stop()
        compass.stop()
        UIApplication.shared.isIdleTimerDisabled = false
    }

    private func save(completion: @escaping () -> Void = {}) {
        writer.whenIdle { [self] in
            file.planes = planes.values.map(ScanFile.Plane.init)
            file.location = places.place
            file.north = compass.estimate.degrees
            writer.perform { [file, folder, replacedFiles, points = cloud.points] in
                var file = file
                file.frames.sort { $0.file < $1.file }
                try JSONEncoder().encode(file).write(to: folder.appending(path: "scan.json"), options: .atomic)
                try PointFile.encode(points).write(to: folder.appending(path: PointFile.name), options: .atomic)
                for name in replacedFiles {
                    try? FileManager.default.removeItem(at: folder.appending(path: "images/\(name)"))
                }
            } completion: { [self] result in
                if case .failure(let failure) = result {
                    error = "Can't save the scan. \(failure.localizedDescription)"
                }
                completion()
            }
        }
    }

    func session(_ session: ARSession, didUpdate frame: ARFrame) {
        let camera = frame.camera
        gate.spacing = CaptureGate.spacing(photos: photoCount, limit: Self.maximumPhotos)
        let decision = gate.update(
            pose: camera.transform, time: frame.timestamp,
            exposure: camera.exposureDuration, focalLength: camera.intrinsics[0][0]
        )
        let tracking = Self.hint(for: camera.trackingState)
        let detail = PhotoWriter.detail(of: frame.capturedImage)
        let isSharp = gate.isSharp(detail, at: frame.timestamp) && !isFocusing
        let isFull = photoCount + writer.pending >= Self.maximumPhotos

        if tracking == nil, !writer.isBusy, decision != .tooFast, isSharp {
            if manualRequested, !isFull {
                manualRequested = false
                takePhoto(frame)
            } else if mode == .auto && isRunning {
                switch gate.choose(
                    decision, pose: camera.transform, uncovered: coverage.uncoveredShare, photos: coveragePhotos
                ) {
                case .add where !isFull: takePhoto(frame)
                case .replace(let id): takePhoto(frame, replacing: id)
                default: break
                }
            }
        }

        guard frame.timestamp - lastRefresh > 0.15 else { return }
        lastRefresh = frame.timestamp
        shortenExposure()
        pose = camera.transform
        places.position = tracking == nil ? camera.transform.position : nil
        if tracking == nil { compass.compare(with: camera.transform.forward) }
        let newGPS = places.place.map { "GPS ±\(Int($0.accuracy.rounded(.up))) m" }
        if gps != newGPS { gps = newGPS }
        let depth = Self.depth(of: frame)
        gate.depth = min(4, max(0.5, depth))
        holdFocus(depth: depth, detail: detail, at: frame.timestamp)
        updateCoverage(frame)
        if tracking == nil, isRunning || photoCount > 0 { addPoints(frame) }
        let newHint = if let tracking {
            tracking
        } else if isFull {
            "Photo limit reached"
        } else if (decision == .tooFast || gate.isOutrun) && (isRunning || manualRequested) {
            "Move slower"
        } else if depth < Self.tooClose {
            "Too close. Step back a little"
        } else if photoCount == 0 {
            mode == .auto ? "Tap the button, then walk slowly" : "Tap to take a photo"
        } else if mode == .auto && !isRunning && !isFull {
            "Paused. Tap the button to continue"
        } else if isRunning, CaptureGate.isOnlyTurning(coveragePhotos) {
            "Don't just turn. Step sideways too"
        } else if isRunning, photoCount >= 5, coverage.uncoveredShare > 0.4 {
            "Step sideways over the blue areas"
        } else {
            String?.none
        }
        if hint != newHint { hint = newHint }
    }

    func refocus() {
        focus.ask()
    }

    private func holdFocus(depth: Float, detail: Float, at time: TimeInterval) {
        guard let camera = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera,
              camera.isFocusModeSupported(.autoFocus) else { return }
        isFocusing = camera.isAdjustingFocus && !focus.isTakingLong(at: time)
        if camera.focusMode == .continuousAutoFocus { focus.askAgain(at: time) }
        guard focus.shouldFocus(depth: depth, detail: detail, isAdjusting: isFocusing, at: time),
              (try? camera.lockForConfiguration()) != nil else { return }
        defer { camera.unlockForConfiguration() }
        if camera.isFocusPointOfInterestSupported { camera.focusPointOfInterest = CGPoint(x: 0.5, y: 0.5) }
        camera.focusMode = .autoFocus
        isFocusing = true
    }

    private func shortenExposure() {
        guard let camera = ARWorldTrackingConfiguration.configurableCaptureDeviceForPrimaryCamera else { return }
        let format = camera.activeFormat
        let timescale = Self.exposureTimescale(
            now: exposureTimescale, sensitivity: camera.iso / format.maxISO)
        guard timescale != exposureTimescale, (try? camera.lockForConfiguration()) != nil else { return }
        defer { camera.unlockForConfiguration() }
        exposureTimescale = timescale
        let longest = CMTime(value: 1, timescale: timescale)
        guard longest >= format.minExposureDuration, longest <= format.maxExposureDuration else { return }
        camera.activeMaxExposureDuration = longest
    }

    static func exposureTimescale(now: CMTimeScale?, sensitivity: Float) -> CMTimeScale {
        switch now {
        case .none: 250
        case .some(100): sensitivity < 0.2 ? 250 : 100
        case .some: sensitivity > 0.7 ? 100 : 250
        }
    }

    func session(_ session: ARSession, didAdd anchors: [ARAnchor]) {
        for case let plane as ARPlaneAnchor in anchors { planes[plane.identifier] = plane }
    }

    func session(_ session: ARSession, didUpdate anchors: [ARAnchor]) {
        for case let plane as ARPlaneAnchor in anchors { planes[plane.identifier] = plane }
    }

    func session(_ session: ARSession, didRemove anchors: [ARAnchor]) {
        for anchor in anchors { planes[anchor.identifier] = nil }
    }

    func session(_ session: ARSession, didFailWithError error: Error) {
        isRunning = false
        self.error = (error as? ARError)?.code == .cameraUnauthorized
            ? "Allow camera access for SpatialObjekt in Settings, then try again."
            : error.localizedDescription
    }

    func sessionWasInterrupted(_ session: ARSession) {
        isRunning = false
        guard photoCount > 0 else { return }
        var task = UIBackgroundTaskIdentifier.invalid
        let end = {
            UIApplication.shared.endBackgroundTask(task)
            task = .invalid
        }
        task = UIApplication.shared.beginBackgroundTask(expirationHandler: end)
        save(completion: end)
    }

    func sessionShouldAttemptRelocalization(_ session: ARSession) -> Bool {
        true
    }

    static func hint(for state: ARCamera.TrackingState) -> String? {
        switch state {
        case .normal: nil
        case .notAvailable: "Starting camera"
        case .limited(.initializing): "Move the phone slowly from side to side"
        case .limited(.excessiveMotion): "Move slower"
        case .limited(.insufficientFeatures): "Point at something with more detail or light"
        case .limited(.relocalizing): "Go back to where you were scanning"
        case .limited: "Tracking is weak. Move slowly"
        }
    }

    private func takePhoto(_ frame: ARFrame, replacing old: Int? = nil) {
        let number = nextNumber
        nextNumber += 1
        let name = Self.fileName(number)
        let record = ScanFile.Frame(file: name, camera: frame.camera, time: frame.timestamp)
        let pose = frame.camera.transform
        let blur = gate.blur
        gate.photoTaken(at: pose)
        coveragePhotos.removeAll { $0.id == old }

        writer.write(frame.capturedImage, to: folder.appending(path: "images/\(name)")) { [self] result in
            switch result {
            case .success(let preview):
                if let old { remove(old) }
                file.frames.append(record)
                photoCount = file.frames.count
                mesh.add(
                    record, pose: pose, preview: preview, planes: planes.values.map(ScanFile.Plane.init),
                    points: cloud.points)
                photos.append(MapPhoto(id: number, pose: pose, preview: preview))
                coveragePhotos.append(Coverage.Photo(record, pose: pose, id: number, blur: blur))
                if number % 20 == 1 { save() }
            case .failure(let failure):
                isRunning = false
                error = "Can't save the photo. \(failure.localizedDescription)"
            }
        }
    }

    private func remove(_ number: Int) {
        let name = Self.fileName(number)
        guard file.frames.contains(where: { $0.file == name }) else { return }
        file.frames.removeAll { $0.file == name }
        photos.removeAll { $0.id == number }
        replacedFiles.append(name)
    }

    private static func fileName(_ number: Int) -> String { String(format: "%05d.jpg", number) }

    private func addPoints(_ frame: ARFrame) {
        guard let features = frame.rawFeaturePoints?.points else { return }
        let camera = frame.camera
        let eye = camera.transform.position
        let size = camera.imageResolution
        func pixel(of point: SIMD3<Float>) -> SIMD2<Int>? {
            let spot = camera.projectPoint(point, orientation: .landscapeRight, viewportSize: size)
            guard spot.x >= 0, spot.y >= 0, spot.x < size.width, spot.y < size.height else { return nil }
            return [Int(spot.x), Int(spot.y)]
        }
        let seen = features.filter {
            simd_distance($0, eye) < PointCloud.farthest && pixel(of: $0) != nil
        }
        let new = cloud.newPoints(in: seen)
        guard !new.isEmpty else { return }
        let colors = PhotoWriter.colors(at: new.compactMap(pixel), in: frame.capturedImage)
        cloud.add(zip(new, colors).map { MapPoint(position: $0, color: $1) })
    }

    private static func depth(of frame: ARFrame) -> Float {
        let eye = frame.camera.transform.position, forward = frame.camera.transform.forward
        let depths = (frame.rawFeaturePoints?.points ?? []).map { simd_dot($0 - eye, forward) }
            .filter { $0 > 0.1 }.sorted()
        guard depths.count >= 10 else { return CaptureGate.usualDepth }
        return depths[depths.count / 2]
    }

    private func updateCoverage(_ frame: ARFrame) {
        guard viewSize.width > 0, !coveragePhotos.isEmpty, !isUpdatingCoverage else { return }
        isUpdatingCoverage = true
        let camera = frame.camera
        let features = frame.rawFeaturePoints?.points ?? []
        let projection = camera.projectionMatrix(
            for: .portrait, viewportSize: viewSize, zNear: 0.01, zFar: 100)
        coverageQueue.async { [weak self, coveragePhotos, viewSize] in
            let grid = Self.coverage(camera, features, by: coveragePhotos, viewSize: viewSize)
            DispatchQueue.main.async {
                guard let self else { return }
                self.isUpdatingCoverage = false
                if grid != self.coverage { self.coverage = grid }
                self.mesh.show(grid, projection: projection)
            }
        }
    }

    private static func coverage(
        _ camera: ARCamera, _ features: [SIMD3<Float>], by photos: [Coverage.Photo], viewSize: CGSize
    ) -> CoverageGrid {
        let eye = camera.transform.position
        let forward = camera.transform.forward
        let visible = features.compactMap { point -> (spot: CGPoint, depth: Float)? in
            let depth = simd_dot(point - eye, forward)
            guard depth > 0.1 else { return nil }
            return (camera.projectPoint(point, orientation: .portrait, viewportSize: viewSize), depth)
        }

        let right = camera.transform.portraitRight
        let up = camera.transform.portraitUp
        let projection = camera.projectionMatrix(
            for: .portrait, viewportSize: viewSize, zNear: 0.01, zFar: 100)

        var grid = CoverageGrid()
        for row in 0..<CoverageGrid.rows {
            for column in 0..<CoverageGrid.columns {
                let x = (CGFloat(column) + 0.5) / CGFloat(CoverageGrid.columns)
                let y = (CGFloat(row) + 0.5) / CGFloat(CoverageGrid.rows)
                let spot = CGPoint(x: x * viewSize.width, y: y * viewSize.height)
                let depth = Coverage.depth(at: spot, near: visible, fallback: 2)
                let ray = forward
                    + right * Float(x * 2 - 1) / projection[0][0]
                    + up * Float(1 - y * 2) / projection[1][1]
                grid.covered[row * CoverageGrid.columns + column] = Coverage.isCovered(
                    eye + ray * depth, from: eye, by: photos)
            }
        }
        return grid
    }
}
