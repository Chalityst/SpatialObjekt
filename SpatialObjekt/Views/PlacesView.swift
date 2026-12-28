import MapKit
import SwiftUI

struct PlacesView: View {
    private struct Spot: Identifiable {
        let scan: Scan
        let path: ScanPath
        var id: URL { scan.id }
    }

    let scans: [Scan]

    @Environment(\.dismiss) private var dismiss
    @State private var spots: [Spot] = []
    @State private var camera = MapCameraPosition.automatic

    var body: some View {
        NavigationStack {
            Map(position: $camera) {
                ForEach(spots) { spot in
                    Marker("\(spot.scan.photoCount) photos", systemImage: "cube", coordinate: spot.path.start)
                        .tint(.cyan)
                    if spot.path.spots.count > 1 {
                        MapPolyline(coordinates: spot.path.spots).stroke(.cyan, lineWidth: 4)
                    }
                }
            }
            .mapStyle(.hybrid)
            .mapControls {
                MapCompass()
                MapScaleView()
            }
            .navigationTitle(scans.count == 1 ? "Scan location" : "Scan locations")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                Button("Done") { dismiss() }
            }
        }
        .task { await load() }
    }

    private func load() async {
        let scans = scans
        spots = await Task.detached {
            scans.compactMap { scan -> Spot? in
                guard let data = try? Data(contentsOf: scan.folder.appending(path: "scan.json")),
                      let file = try? JSONDecoder().decode(ScanFile.self, from: data),
                      let path = ScanPath(file) else { return nil }
                return Spot(scan: scan, path: path)
            }
        }.value
        if spots.count == 1, let spot = spots.first {
            camera = .region(MKCoordinateRegion(
                center: spot.path.start, latitudinalMeters: 80, longitudinalMeters: 80))
        }
    }
}
