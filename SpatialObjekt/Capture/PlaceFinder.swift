import CoreLocation

final class PlaceFinder: NSObject, CLLocationManagerDelegate {
    private static let oldest: TimeInterval = 3

    private(set) var place: ScanFile.Place?
    var position: SIMD3<Float>?
    var onAllowed: () -> Void = {}
    private let manager = CLLocationManager()
    private var isWanted = false

    override init() {
        super.init()
        manager.delegate = self
        manager.desiredAccuracy = kCLLocationAccuracyBest
    }

    func start() {
        isWanted = true
        manager.requestWhenInUseAuthorization()
        manager.startUpdatingLocation()
    }

    func stop() {
        isWanted = false
        manager.stopUpdatingLocation()
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let isAllowed = [.authorizedWhenInUse, .authorizedAlways].contains(manager.authorizationStatus)
        guard isWanted, isAllowed else { return }
        manager.startUpdatingLocation()
        onAllowed()
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard isWanted, let position else { return }
        for location in locations { place = Self.better(place, location, at: position) }
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {}

    static func better(
        _ place: ScanFile.Place?, _ location: CLLocation, at position: SIMD3<Float>, now: Date = .now
    ) -> ScanFile.Place? {
        guard location.horizontalAccuracy >= 0, now.timeIntervalSince(location.timestamp) < oldest,
              location.horizontalAccuracy < place?.accuracy ?? .infinity else { return place }
        return ScanFile.Place(
            latitude: location.coordinate.latitude, longitude: location.coordinate.longitude,
            altitude: location.verticalAccuracy > 0 ? location.altitude : nil,
            accuracy: location.horizontalAccuracy, x: position.x, z: position.z)
    }
}
