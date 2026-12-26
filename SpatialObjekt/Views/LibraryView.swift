import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var library: ScanLibrary
    @State private var capture: CaptureSession?
    @State private var exported: ExportedFile?
    @State private var exporting: Scan?
    @State private var deleting: Scan?

    var body: some View {
        NavigationStack {
            Group {
                if library.scans.isEmpty {
                    ContentUnavailableView(
                        "No scans yet", systemImage: "cube.transparent",
                        description: Text("Scan a real place, then turn it into a Roblox map on your computer.")
                    )
                } else {
                    List(library.scans) { scan in
                        ScanRow(scan: scan, isExporting: exporting == scan) { export(scan) }
                            .swipeActions {
                                Button("Delete", systemImage: "trash") { deleting = scan }
                                    .tint(.red)
                            }
                    }
                }
            }
            .navigationTitle("SpatialObjekt")
            .safeAreaInset(edge: .bottom) {
                Button(action: startCapture) {
                    Label("New scan", systemImage: "viewfinder")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 8)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .padding()
            }
        }
        .fullScreenCover(item: $capture, onDismiss: library.reload) { CaptureView(capture: $0) }
        .sheet(item: $exported) { ShareSheet(url: $0.url) }
        .confirmationDialog(
            "Delete this scan and its photos?", isPresented: .isPresent($deleting),
            titleVisibility: .visible, presenting: deleting
        ) { scan in
            Button("Delete", role: .destructive) { library.delete(scan) }
        }
        .alert("Something went wrong", isPresented: .isPresent($library.error)) {} message: {
            Text(library.error ?? "")
        }
    }

    private func startCapture() {
        let new = library.newFolder()
        capture = CaptureSession(folder: new.folder, name: new.name)
    }

    private func export(_ scan: Scan) {
        exporting = scan
        Task { @MainActor in
            defer { exporting = nil }
            do {
                exported = ExportedFile(url: try await ScanLibrary.export(scan))
            } catch {
                library.error = "Can't zip the scan. \(error.localizedDescription)"
            }
        }
    }
}

extension CaptureSession: Identifiable {}

private struct ExportedFile: Identifiable {
    let url: URL
    var id: URL { url }
}

private struct ScanRow: View {
    let scan: Scan
    let isExporting: Bool
    let share: () -> Void

    @State private var preview: UIImage?

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                Color(.secondarySystemFill)
                if let preview {
                    Image(uiImage: preview).resizable().scaledToFill()
                }
            }
            .frame(width: 56, height: 72)
            .clipShape(.rect(cornerRadius: 8))

            VStack(alignment: .leading, spacing: 4) {
                Text(scan.date, format: .dateTime.day().month().year().hour().minute())
                    .font(.headline)
                Text("\(scan.photoCount) photos, \(scan.surfaceCount) surfaces")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if isExporting {
                ProgressView()
            } else {
                Button("Share", systemImage: "square.and.arrow.up", action: share)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
        }
        .task {
            guard let url = scan.firstPhoto,
                  let small = await UIImage(contentsOfFile: url.path)?
                    .byPreparingThumbnail(ofSize: CGSize(width: 288, height: 216)),
                  let image = small.cgImage else { return }
            preview = UIImage(cgImage: image, scale: 1, orientation: .right)
        }
    }
}

private struct ShareSheet: UIViewControllerRepresentable {
    let url: URL

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [url], applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

extension Binding where Value == Bool {
    /// True while the optional holds a value. Setting it to false clears the optional.
    static func isPresent<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding { value.wrappedValue != nil } set: { if !$0 { value.wrappedValue = nil } }
    }
}
