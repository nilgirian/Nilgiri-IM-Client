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
        context.coordinator.controller.playMode = session.mode
        context.coordinator.controller.viewportPixelSize = CGSize(
            width: view.bounds.width * view.contentScaleFactor,
            height: view.bounds.height * view.contentScaleFactor
        )
        context.coordinator.controller.apply(world: session.world)
        return view
    }

    func updateUIView(_ view: SCNView, context: Context) {
        context.coordinator.session = session
        context.coordinator.controller.cameraMode = session.cameraMode
        context.coordinator.controller.playMode = session.mode
        context.coordinator.controller.orbitYaw = Float(session.orbitYaw)
        context.coordinator.controller.orbitPitch = Float(session.orbitPitch)
        context.coordinator.controller.zoom = Float(session.zoom)
        context.coordinator.controller.viewportPixelSize = CGSize(
            width: view.bounds.width * view.contentScaleFactor,
            height: view.bounds.height * view.contentScaleFactor
        )
        context.coordinator.controller.onTapEntity = { id in
            session.tapEntity(id)
        }
        let coordinator = context.coordinator
        session.onLiveFrame = { [weak coordinator] in
            coordinator?.controller.renderLiveFrame()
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
        private var pinchStart: Double = 1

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
            session.adjustOrbitYaw(by: Double(-dx * 0.005))
            session.adjustOrbitPitch(by: Double(dy * 0.004))
            controller.orbitYaw = Float(session.orbitYaw)
            controller.orbitPitch = Float(session.orbitPitch)
            controller.apply(world: session.world)
        }

        @MainActor
        @objc func pinched(_ gesture: UIPinchGestureRecognizer) {
            if gesture.state == .began {
                pinchStart = session.zoom
            }
            session.setZoom(pinchStart * Double(gesture.scale))
            controller.zoom = Float(session.zoom)
            controller.apply(world: session.world)
        }
    }
}
