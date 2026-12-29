import simd

struct LiveSurface {
    private static let mostPictures = 40
    private static let mostMaps = 12
    private static let recent = 5

    private var pictures: [PhotoDepth.Picture] = []
    private var maps: [DepthMap] = []
    private var volume = LiveVolume()

    mutating func remember(_ picture: PhotoDepth.Picture) {
        pictures.append(picture)
        if pictures.count > Self.mostPictures { pictures.removeFirst() }
    }

    mutating func grow(planes: [ScanFile.Plane], points: [SIMD3<Float>] = []) -> [SIMD3<Int32>: LiveVolume.Mesh] {
        guard let picture = pictures.last else { return [:] }
        let view = picture.view
        let isNew = maps.suffix(Self.recent).allSatisfy {
            simd_distance($0.view.position, view.position) > 0.1
                || CaptureGate.angle(between: $0.view.forward, and: view.forward) > 0.12
        }
        let sources = PhotoDepth.sources(for: view, from: pictures.map(\.view))
        guard isNew, !sources.isEmpty else { return [:] }

        let map = PhotoDepth.measure(picture, sources.map { pictures[$0] })
        let earlier = maps
        maps.append(map)
        if maps.count > Self.mostMaps { maps.removeFirst() }
        guard !earlier.isEmpty else { return [:] }
        let checked = PhotoDepth.check(map, against: earlier).agreeing(with: points)
        guard checked.isSure.contains(true) else { return [:] }
        return volume.add(checked, planes: planes)
    }
}
