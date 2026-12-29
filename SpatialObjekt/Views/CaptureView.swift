import SwiftUI

struct CaptureView: View {
    @ObservedObject var capture: CaptureSession
    @Environment(\.dismiss) private var dismiss
    @State private var confirmsDiscard = false
    @State private var isSaving = false
    @State private var confirmsShortScan = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            GeometryReader { proxy in
                CameraView(session: capture.session, mesh: capture.mesh)
                    .onTapGesture { capture.refocus() }
                    .onChange(of: proxy.size, initial: true) { capture.viewSize = proxy.size }
            }
            .aspectRatio(capture.pictureShape, contentMode: .fit)
            .padding(.top, 52)
            .frame(maxHeight: .infinity, alignment: .top)

            CaptureControls(
                mode: capture.mode, isRunning: capture.isRunning, hint: capture.hint, gps: capture.gps,
                photoCount: capture.photoCount, lastPreview: capture.photos.last?.preview,
                map: ScanMap(points: capture.cloud.points, photos: capture.photos, pose: capture.pose, session: capture.session),
                select: capture.select,
                shutter: capture.shutter,
                close: { capture.photoCount == 0 ? discard() : (confirmsDiscard = true) },
                finish: { capture.photoCount < CaptureSession.photosForMesh ? (confirmsShortScan = true) : finish() }
            )
            .disabled(isSaving)

            if isSaving {
                ProgressView("Saving")
                    .padding(24)
                    .background(.ultraThinMaterial, in: .rect(cornerRadius: 16))
            }
        }
        .statusBarHidden()
        .onAppear { capture.start() }
        .confirmationDialog("Delete this scan?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
            Button("Delete \(capture.photoCount) photos", role: .destructive, action: discard)
            Button("Save and close", action: finish)
            Button("Keep scanning", role: .cancel) {}
        }
        .confirmationDialog(
            "Only \(capture.photoCount) photos", isPresented: $confirmsShortScan, titleVisibility: .visible
        ) {
            Button("Finish anyway", action: finish)
            Button("Keep scanning", role: .cancel) {}
        } message: {
            Text("A 3D mesh needs at least \(CaptureSession.photosForMesh) photos. A room needs 100 or more.")
        }
        .alert("Something went wrong", isPresented: .isPresent($capture.error)) {
            Button("OK") {
                isSaving = false
                if capture.photoCount == 0 { discard() }
            }
        } message: {
            Text(capture.error ?? "")
        }
    }

    private func finish() {
        isSaving = true
        capture.finish { dismiss() }
    }

    private func discard() {
        capture.discard { dismiss() }
    }
}

struct CaptureControls: View {
    var mode: CaptureSession.Mode
    var isRunning: Bool
    var hint: String?
    var gps: String?
    var photoCount: Int
    var lastPreview: UIImage?
    var map: ScanMap
    var select: (CaptureSession.Mode) -> Void
    var shutter: () -> Void
    var close: () -> Void
    var finish: () -> Void

    @State private var showsHelp = false

    var body: some View {
        VStack(spacing: 20) {
            HStack {
                Button("Close", systemImage: "xmark", action: close)
                Spacer()
                if let gps {
                    Label(gps, systemImage: "location.fill")
                        .labelStyle(.titleAndIcon)
                        .font(.footnote.monospacedDigit())
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.35), in: .capsule)
                    Spacer()
                }
                Button("Help", systemImage: "questionmark.circle") { showsHelp = true }
            }
            .labelStyle(.iconOnly)
            .font(.title)

            if let hint {
                Text(hint)
                    .font(.title3.weight(.medium))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                    .background(.black.opacity(0.35), in: .capsule)
            }

            Spacer()

            if photoCount > 0 {
                map
                    .frame(width: 200, height: 134)
                    .background(.black.opacity(0.12))
                    .clipShape(.rect(cornerRadius: 24))
                    .overlay(RoundedRectangle(cornerRadius: 24).stroke(.white.opacity(0.6)))
            }
            if !isRunning {
                modePicker
            }
            HStack {
                counter.frame(maxWidth: .infinity, alignment: .leading)
                shutterButton
                nextButton.frame(maxWidth: .infinity, alignment: .trailing)
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 32)
        .padding(.vertical, 12)
        .sheet(isPresented: $showsHelp) { CaptureHelp() }
    }

    private var modePicker: some View {
        HStack(spacing: 0) {
            ForEach(CaptureSession.Mode.allCases, id: \.self) { item in
                Button(item.rawValue) { select(item) }
                    .font(.headline.weight(.regular))
                    .padding(.horizontal, 20)
                    .padding(.vertical, 8)
                    .background(item == mode ? AnyShapeStyle(.white.opacity(0.25)) : AnyShapeStyle(.clear), in: .capsule)
                    .accessibilityAddTraits(item == mode ? .isSelected : [])
            }
        }
        .padding(4)
        .background(.black.opacity(0.35), in: .capsule)
        .overlay(Capsule().stroke(.white.opacity(0.6)))
    }

    private var counter: some View {
        ZStack {
            if let lastPreview {
                Image(uiImage: lastPreview).resizable().scaledToFill()
            }
            Color.black.opacity(0.45)
            Text("\(photoCount)/\(CaptureSession.maximumPhotos)")
                .font(.caption.monospacedDigit())
        }
        .frame(width: 60, height: 60)
        .clipShape(.rect(cornerRadius: 14))
        .overlay {
            RoundedRectangle(cornerRadius: 14).stroke(.white.opacity(0.5), lineWidth: 3)
            RoundedRectangle(cornerRadius: 14)
                .trim(to: CGFloat(photoCount) / CGFloat(CaptureSession.maximumPhotos))
                .stroke(.cyan, lineWidth: 3)
        }
        .accessibilityElement()
        .accessibilityLabel("\(photoCount) of \(CaptureSession.maximumPhotos) photos")
    }

    private var shutterButton: some View {
        Button(action: shutter) {
            ZStack {
                Circle().stroke(.white, lineWidth: 3)
                if isRunning {
                    Image(systemName: "pause").font(.system(size: 34, weight: .light))
                } else {
                    Circle().fill(.white).padding(8)
                }
            }
            .frame(width: 84, height: 84)
            .contentShape(.circle)
        }
        .accessibilityLabel(isRunning ? "Pause" : mode == .auto ? "Start scanning" : "Take photo")
    }

    private var nextButton: some View {
        Button(action: finish) {
            Image(systemName: "chevron.right")
                .font(.title2.weight(.semibold))
                .foregroundStyle(.black)
                .frame(width: 60, height: 60)
                .background(.white, in: .circle)
        }
        .disabled(photoCount == 0)
        .opacity(photoCount == 0 ? 0.3 : 1)
        .accessibilityLabel("Finish scan")
    }
}

struct CaptureHelp: View {
    var body: some View {
        NavigationStack {
            List {
                Label("Walk sideways around the place. Turning on the spot gives no depth.", systemImage: "figure.walk")
                Label("Go around at least twice: once looking across, once looking down.", systemImage: "arrow.triangle.2.circlepath")
                Label("Strong blue needs photos. Pale blue has photos but no 3D shape yet. Step sideways until it clears.", systemImage: "square.grid.3x3.fill")
                Label("White triangles show the 3D shape measured so far.", systemImage: "square.3.layers.3d")
                Label("If the picture looks soft, tap it to focus again.", systemImage: "camera.metering.center.weighted")
                Label("Blank walls, glass, mirrors and moving people don't scan well.", systemImage: "exclamationmark.triangle")
            }
            .navigationTitle("How to scan")
            .navigationBarTitleDisplayMode(.inline)
        }
        .presentationDetents([.medium, .large])
    }
}
