import ARKit
import Combine
import SwiftUI

struct CameraView: UIViewRepresentable {
    let session: ARSession
    let mesh: LiveMesh

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView()
        view.session = session
        view.delegate = context.coordinator
        view.rendersContinuously = true
        view.scene.rootNode.addChildNode(mesh.pieces)
        context.coordinator.slowDownWhenHot(view)
        return view
    }

    func updateUIView(_ view: ARSCNView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(mesh: mesh) }

    final class Coordinator: NSObject, ARSCNViewDelegate {
        private let mesh: LiveMesh
        private var heat: AnyCancellable?

        init(mesh: LiveMesh) {
            self.mesh = mesh
        }

        func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
            guard let camera = renderer.pointOfView, mesh.tint.parent !== camera else { return }
            camera.addChildNode(mesh.tint)
        }

        func slowDownWhenHot(_ view: ARSCNView) {
            heat = NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
                .map { _ in }
                .prepend(())
                .receive(on: DispatchQueue.main)
                .sink { [weak view] in
                    let state = ProcessInfo.processInfo.thermalState
                    view?.preferredFramesPerSecond = state == .serious || state == .critical ? 30 : 60
                }
        }
    }
}
