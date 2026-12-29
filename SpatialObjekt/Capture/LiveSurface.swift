import simd

struct LiveSurface {
    private static let mostPictures = 40
    private static let mostMaps = 12

    private var pictures: [PhotoDepth.Picture] = []
    private var maps: [DepthMap] = []
    private var measured: [Coverage.Photo] = []
    private var builder = PhotoRelief.Builder()

    mutating func remember(_ picture: PhotoDepth.Picture) {
        pictures.append(picture)
        if pictures.count > Self.mostPictures { pictures.removeFirst() }
    }

    mutating func grow(planes: [ScanFile.Plane]) -> [PhotoRelief] {
        guard let picture = pictures.last else { return [] }
        let view = picture.view
        let isNew = measured.allSatisfy {
            simd_distance($0.position, view.position) > 0.2
                || CaptureGate.angle(between: $0.forward, and: view.forward) > 0.17
        }
        let sources = PhotoDepth.sources(for: view, from: pictures.map(\.view))
        guard isNew, !sources.isEmpty else { return [] }

        let map = PhotoDepth.measure(picture, sources.map { pictures[$0] })
        measured.append(view)
        maps.append(map)
        if maps.count > Self.mostMaps { maps.removeFirst() }
        let earlier = Array(maps.dropLast())
        guard let previous = earlier.last else { return [] }
        let others = Array(earlier.dropLast()) + [map]
        return [PhotoDepth.check(previous, against: others), PhotoDepth.check(map, against: earlier)]
            .compactMap { builder.add($0, planes: planes) }
    }
}
