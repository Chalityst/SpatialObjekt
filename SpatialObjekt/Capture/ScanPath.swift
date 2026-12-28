import CoreLocation
import simd

struct ScanPath {
    private static let metresPerDegree = 111_320.0
    private static let spacing: Float = 0.5

    var start: CLLocationCoordinate2D
    var spots: [CLLocationCoordinate2D]

    init?(_ file: ScanFile) {
        guard let place = file.location else { return nil }
        let fix = SIMD2(place.x, place.z)
        guard let north = file.north else {
            start = Self.coordinate(place, .zero)
            spots = []
            return
        }
        let turn = Float(-north * .pi / 180)
        var kept: [SIMD2<Float>] = []
        for frame in file.frames {
            guard let position = simd_float4x4(values: frame.transform)?.position else { continue }
            let spot = SIMD2(position.x, position.z)
            if let last = kept.last, simd_distance(last, spot) < Self.spacing { continue }
            kept.append(spot)
        }
        spots = kept.map { spot in
            let away = spot - fix
            let east = cos(turn) * away.x + sin(turn) * away.y
            let south = cos(turn) * away.y - sin(turn) * away.x
            return Self.coordinate(place, SIMD2(east, -south))
        }
        start = spots.first ?? Self.coordinate(place, .zero)
    }

    private static func coordinate(_ place: ScanFile.Place, _ away: SIMD2<Float>) -> CLLocationCoordinate2D {
        let shrink = max(cos(place.latitude * .pi / 180), 0.01)
        return CLLocationCoordinate2D(
            latitude: place.latitude + Double(away.y) / metresPerDegree,
            longitude: place.longitude + Double(away.x) / (metresPerDegree * shrink))
    }
}
