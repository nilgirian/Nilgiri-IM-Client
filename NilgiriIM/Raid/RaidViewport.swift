import SceneKit
import SwiftUI
import UIKit

/// SceneKit viewport with tap-to-target, two-finger camera pan, and pinch zoom.
struct RaidViewport: UIViewRepresentable {
    @ObservedObject var session: RaidSession

    func makeCoordinator() -> Coordinator {
        Coordinator(session: session)
    }

    func makeUIView(context: Context) -> SCNView {
        let view = SCNView()
        view.scene = context.coordinator.controller.scene
        view.pointOfView = context.coordinator.controller.cameraNode
        view.backgroundColor = .black
        view.antialiasingMode = .multisampling4X
        view.autoenablesDefaultLighting = false
        view.allowsCameraControl = false
        view.isPlaying = true
        view.rendersContinuously = true

        let tap = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.tapped(_:)))
        tap.numberOfTouchesRequired = 1
        view.addGestureRecognizer(tap)

        let pan = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.panned(_:)))
        pan.minimumNumberOfTouches = 2
        pan.maximumNumberOfTouches = 2
        view.addGestureRecognizer(pan)

        let pinch = UIPinchGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.pinched(_:)))
        view.addGestureRecognizer(pinch)

        context.coordinator.view = view
        context.coordinator.controller.apply(world: session.world)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.session = session
        context.coordinator.controller.cameraMode = session.cameraMode
        context.coordinator.controller.cameraYaw = Float(session.cameraYaw)
        context.coordinator.controller.onTapEntity = { id in
            session.tapEntity(id)
        }
        context.coordinator.controller.apply(world: session.world)
        view.pointOfView = context.coordinator.controller.cameraNode
    }

    @MainActor
    final class Coordinator: NSObject {
        var session: RaidSession
        let controller = RaidSceneController()
        weak var view: SCNView?
        private var lastPan = CGPoint.zero
        private var pinchStart: Float = 1

        init(session: RaidSession) {
            self.session = session
        }

        @MainActor
        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view else { return }
            let point = gesture.location(in: view)
            let hits = view.hitTest(point, options: [
                .searchMode: SCNHitTestSearchMode.all.rawValue,
                .ignoreHiddenNodes: true
            ])
            for hit in hits {
                if let id = controller.entityId(from: hit) {
                    controller.onTapEntity?(id)
                    return
                }
            }
        }

        @MainActor
        @objc func panned(_ gesture: UIPanGestureRecognizer) {
            let translation = gesture.translation(in: view)
            if gesture.state == .began {
                lastPan = .zero
            }
            let dx = Float(translation.x - lastPan.x)
            let dy = Float(translation.y - lastPan.y)
            lastPan = translation
            session.adjustCameraYaw(by: Double(-dx * 0.005))
            controller.cameraYaw = Float(session.cameraYaw)
            controller.orbitPitch = Float(RaidMath.clamp(Double(controller.orbitPitch + dy * 0.004), min: -0.2, max: 1.1))
            controller.apply(world: session.world)
        }

        @MainActor
        @objc func pinched(_ gesture: UIPinchGestureRecognizer) {
            if gesture.state == .began {
                pinchStart = controller.zoom
            }
            let next = pinchStart * Float(gesture.scale)
            controller.zoom = Float(RaidMath.clamp(Double(next), min: 0.45, max: 2.8))
            controller.apply(world: session.world)
        }
    }
}
