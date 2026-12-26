import Foundation

struct Scan: Identifiable, Hashable {
    let folder: URL
    let name: String
    let date: Date
    let photoCount: Int
    let surfaceCount: Int
    let firstPhoto: URL?

    var id: URL { folder }
}

/// The scans in the app's Documents folder, which also shows up in Files and Finder.
final class ScanLibrary: ObservableObject {
    @Published private(set) var scans: [Scan] = []
    @Published var error: String?

    private let root = URL.documentsDirectory

    init() {
        reload()
    }

    func reload() {
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: root, includingPropertiesForKeys: [.creationDateKey])) ?? []
        scans = folders.compactMap(Self.scan).sorted { $0.date > $1.date }
    }

    func newFolder(now: Date = .now) -> (folder: URL, name: String) {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH-mm-ss"
        let name = "Scan \(formatter.string(from: now))"
        return (root.appending(path: name), name)
    }

    func delete(_ scan: Scan) {
        do {
            try FileManager.default.removeItem(at: scan.folder)
        } catch {
            self.error = "Can't delete the scan. \(error.localizedDescription)"
        }
        reload()
    }

    private static func scan(at folder: URL) -> Scan? {
        guard let data = try? Data(contentsOf: folder.appending(path: "scan.json")),
              let file = try? JSONDecoder().decode(ScanFile.self, from: data) else { return nil }
        let date = (try? folder.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
        return Scan(
            folder: folder, name: file.name, date: date,
            photoCount: file.frames.count, surfaceCount: file.planes.count,
            firstPhoto: file.frames.first.map { folder.appending(path: "images/\($0.file)") }
        )
    }

    /// Zips the scan into the temporary folder. The system's file coordinator does the zipping.
    static func export(_ scan: Scan) async throws -> URL {
        try await Task.detached {
            let target = FileManager.default.temporaryDirectory.appending(path: "\(scan.name).zip")
            try? FileManager.default.removeItem(at: target)
            var coordination: NSError?
            var copy: Result<Void, Error> = .failure(CocoaError(.fileReadUnknown))
            NSFileCoordinator().coordinate(
                readingItemAt: scan.folder, options: .forUploading, error: &coordination
            ) { zip in
                copy = Result { try FileManager.default.copyItem(at: zip, to: target) }
            }
            if let coordination { throw coordination }
            try copy.get()
            return target
        }.value
    }
}
