import SceneKit
import SwiftUI
import UIKit

/// SceneKit viewport with tap-to-target, two-finger camera pan, and pinch zoom.
/// On a Mac, trackpad scroll also orbits and trackpad pinch zooms through the same paths.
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

        // Mac only: trackpad two-finger scroll (and mouse wheel) orbits the camera.
        // Scroll gestures carry no touches, so the touch pan above never sees them.
        // Touch drags that reach this recognizer are ignored in the handler.
        if RaidMacControls.isRunningOnMac {
            let scroll = UIPanGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.scrollPanned(_:)))
            scroll.allowedScrollTypesMask = .all
            // Never claim finger or pointer drags; only scroll events.
            scroll.allowedTouchTypes = []
            scroll.cancelsTouchesInView = false
            view.addGestureRecognizer(scroll)
        }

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
        context.coordinator.controller.localMoveProvider = { [weak session] in
            guard let session else { return RaidSceneController.LocalMoveInput(dx: 0, dz: 0, facing: 0) }
            return RaidSceneController.LocalMoveInput(dx: session.liveMoveX, dz: session.liveMoveZ, facing: session.liveFacing)
        }
        session.onLiveFrame = { [weak coordinator] in
            coordinator?.controller.renderLiveFrame()
        }
        session.localStopPositionProvider = { [weak coordinator] in
            coordinator?.controller.localPredictedPosition
        }
        session.deathClipProgressProvider = { [weak coordinator] in
            coordinator?.controller.localDeathClipProgress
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
        private var lastScrollPan = CGPoint.zero

        init(session: RaidSession) {
            self.session = session
        }

        @MainActor
        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            if RaidMacControls.isRunningOnMac {
                RaidMacKeyboardRouter.shared.reclaimFirstResponderIfNeeded()
            }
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

        /// Mac trackpad scroll: same orbit mapping as the two-finger touch pan.
        @MainActor
        @objc func scrollPanned(_ gesture: UIPanGestureRecognizer) {
            guard gesture.numberOfTouches == 0 else { return }
            let translation = gesture.translation(in: view)
            if gesture.state == .began {
                lastScrollPan = .zero
            }
            let dx = Float(translation.x - lastScrollPan.x)
            let dy = Float(translation.y - lastScrollPan.y)
            lastScrollPan = translation
            guard gesture.state == .began || gesture.state == .changed else { return }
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
