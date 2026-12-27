import ARKit
import Combine
import SwiftUI

struct CameraView: UIViewRepresentable {
    let session: ARSession

    func makeUIView(context: Context) -> ARSCNView {
        let view = ARSCNView()
        view.session = session
        view.delegate = context.coordinator
        view.rendersContinuously = true
        context.coordinator.slowDownWhenHot(view)
        return view
    }

    func updateUIView(_ view: ARSCNView, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator() }

    final class Coordinator: NSObject, ARSCNViewDelegate {
        private var heat: AnyCancellable?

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

        func renderer(_ renderer: SCNSceneRenderer, didAdd node: SCNNode, for anchor: ARAnchor) {
            guard let plane = anchor as? ARPlaneAnchor, let device = renderer.device,
                  let geometry = ARSCNPlaneGeometry(device: device) else { return }
            geometry.update(from: plane.geometry)
            let material = SCNMaterial()
            material.fillMode = .lines
            material.lightingModel = .constant
            material.diffuse.contents = UIColor.white
            material.isDoubleSided = true
            geometry.materials = [material]
            node.addChildNode(SCNNode(geometry: geometry))
        }

        func renderer(_ renderer: SCNSceneRenderer, didUpdate node: SCNNode, for anchor: ARAnchor) {
            guard let plane = anchor as? ARPlaneAnchor,
                  let geometry = node.childNodes.first?.geometry as? ARSCNPlaneGeometry else { return }
            geometry.update(from: plane.geometry)
        }
    }
}
