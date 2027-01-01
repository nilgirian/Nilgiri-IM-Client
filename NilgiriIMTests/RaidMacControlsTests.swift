import GameController
import UIKit
import XCTest
@testable import NilgiriIM

@MainActor
private final class MockMacKeyboardSink: RaidMacKeyboardSink {
    var moves: [(padX: Double, padY: Double, strafe: Double)] = []
    var lastMove: (padX: Double, padY: Double, strafe: Double) {
        moves.last ?? (0, 0, 0)
    }

    func setMacKeyboardMove(padX: Double, padY: Double, strafe: Double) {
        moves.append((padX, padY, strafe))
    }
}

final class RaidMacControlsTests: XCTestCase {
    func testArrowAndStrafeMapping() {
        XCTAssertEqual(RaidMacKeyState.key(for: UIKeyboardHIDUsage.keyboardUpArrow), .forward)
        XCTAssertEqual(RaidMacKeyState.key(for: UIKeyboardHIDUsage.keyboardDownArrow), .backward)
        XCTAssertEqual(RaidMacKeyState.key(for: UIKeyboardHIDUsage.keyboardLeftArrow), .turnLeft)
        XCTAssertEqual(RaidMacKeyState.key(for: UIKeyboardHIDUsage.keyboardRightArrow), .turnRight)
        XCTAssertEqual(RaidMacKeyState.key(for: UIKeyboardHIDUsage.keyboardZ), .strafeLeft)
        XCTAssertEqual(RaidMacKeyState.key(for: UIKeyboardHIDUsage.keyboardX), .strafeRight)
        XCTAssertNil(RaidMacKeyState.key(for: UIKeyboardHIDUsage.keyboardY))
        XCTAssertEqual(RaidMacKeyState.key(for: GCKeyCode.keyZ), .strafeLeft)
        XCTAssertEqual(RaidMacKeyState.key(for: GCKeyCode.keyX), .strafeRight)
        XCTAssertNil(RaidMacKeyState.key(for: GCKeyCode.keyY))
    }

    func testHeldKeysCombineAndRelease() {
        var state = RaidMacKeyState()
        state.set(.forward, pressed: true)
        state.set(.strafeLeft, pressed: true)
        XCTAssertEqual(state.axes.padY, 1)
        XCTAssertEqual(state.axes.strafe, -1)
        XCTAssertEqual(state.axes.padX, 0)

        state.set(.turnRight, pressed: true)
        state.set(.strafeRight, pressed: true)
        XCTAssertEqual(state.axes.padX, 1)
        XCTAssertEqual(state.axes.strafe, 0)

        state.set(.forward, pressed: false)
        state.set(.backward, pressed: true)
        XCTAssertEqual(state.axes.padY, -1)

        state.clear()
        XCTAssertTrue(state.isIdle)
        XCTAssertEqual(state.axes.padX, 0)
        XCTAssertEqual(state.axes.padY, 0)
        XCTAssertEqual(state.axes.strafe, 0)
    }

    @MainActor
    func testKeyCommandsClaimArrowsAndZXWithSystemPriority() {
        let commands = RaidMacKeyState.makeKeyCommands(action: #selector(RaidMacKeyCaptureController.raidHandleMacKeyCommand(_:)))
        let inputs = Set(commands.compactMap(\.input))
        XCTAssertEqual(
            inputs,
            Set([
                UIKeyCommand.inputUpArrow,
                UIKeyCommand.inputDownArrow,
                UIKeyCommand.inputLeftArrow,
                UIKeyCommand.inputRightArrow,
                "z",
                "x"
            ])
        )
        XCTAssertTrue(commands.allSatisfy { $0.wantsPriorityOverSystemBehavior })
    }

    @MainActor
    func testRouterReentryAfterDetachAndChatEditingWorks() {
        var simulatedAxes: (padX: Double, padY: Double, strafe: Double) = (0, 0, 0)
        let router = RaidMacKeyboardRouter(
            isRunningOnMac: { true },
            isApplicationActive: { true },
            gcKeyboardAxes: { simulatedAxes }
        )

        // First raid entry
        let session1 = MockMacKeyboardSink()
        let controller1 = RaidMacKeyCaptureController()
        controller1.loadViewIfNeeded()
        router.attach(session: session1, controller: controller1)
        XCTAssertTrue(router.isActive)
        XCTAssertFalse(router.isTextInputFocused)

        simulatedAxes = (0, 1, -1)
        router.pollForFrame()
        XCTAssertEqual(session1.lastMove.padY, 1)
        XCTAssertEqual(session1.lastMove.strafe, -1)

        // Leave first raid
        router.detach(controller: controller1)
        XCTAssertFalse(router.isActive)
        XCTAssertEqual(session1.lastMove.padY, 0)
        XCTAssertEqual(session1.lastMove.strafe, 0)

        // Chat text field in TranscriptView begins editing between raids
        let chatField = UITextField()
        NotificationCenter.default.post(name: UITextField.textDidBeginEditingNotification, object: chatField)

        // Second raid entry (new session & controller)
        let session2 = MockMacKeyboardSink()
        let controller2 = RaidMacKeyCaptureController()
        controller2.loadViewIfNeeded()
        router.attach(session: session2, controller: controller2)
        XCTAssertTrue(router.isActive)
        XCTAssertFalse(router.isTextInputFocused)

        simulatedAxes = (1, 1, 0)
        router.pollForFrame()
        XCTAssertEqual(session2.lastMove.padX, 1)
        XCTAssertEqual(session2.lastMove.padY, 1)
        // First session did not receive second raid's movement
        XCTAssertEqual(session1.lastMove.padX, 0)
        XCTAssertEqual(session1.lastMove.padY, 0)

        // Resume handoff replacement: new controller attaches before old one dismantles
        let session3 = MockMacKeyboardSink()
        let controller3 = RaidMacKeyCaptureController()
        controller3.loadViewIfNeeded()
        router.attach(session: session3, controller: controller3)
        XCTAssertEqual(session2.lastMove.padX, 0)
        XCTAssertEqual(session2.lastMove.padY, 0)
        router.detach(controller: controller2) // stale detach must not drop session3
        XCTAssertTrue(router.isActive)

        simulatedAxes = (0, -1, 1)
        router.pollForFrame()
        XCTAssertEqual(session3.lastMove.padY, -1)
        XCTAssertEqual(session3.lastMove.strafe, 1)
    }

    @MainActor
    func testOnlyRaidTextFieldsSuppressMacRaidKeys() {
        var simulatedAxes: (padX: Double, padY: Double, strafe: Double) = (0, 1, 0)
        let router = RaidMacKeyboardRouter(
            isRunningOnMac: { true },
            isApplicationActive: { true },
            gcKeyboardAxes: { simulatedAxes }
        )

        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 400, height: 300))
        let chatVC = UIViewController()
        let chatField = UITextField()
        chatVC.view.addSubview(chatField)

        let raidRootVC = UIViewController()
        let captureController = RaidMacKeyCaptureController()
        raidRootVC.addChild(captureController)
        raidRootVC.view.addSubview(captureController.view)
        captureController.didMove(toParent: raidRootVC)
        let raidField = UITextField()
        raidRootVC.view.addSubview(raidField)

        // Put both hierarchies in the window (mimicking TranscriptView underneath fullScreenCover)
        let container = UIView(frame: window.bounds)
        container.addSubview(chatVC.view)
        container.addSubview(raidRootVC.view)
        window.addSubview(container)
        window.makeKeyAndVisible()

        let session = MockMacKeyboardSink()
        router.attach(session: session, controller: captureController)

        // Focused chat field underneath the raid cover must NOT suppress raid keys
        XCTAssertTrue(chatField.becomeFirstResponder())
        XCTAssertFalse(router.isInRaidPresentation(chatField))
        XCTAssertFalse(router.isTextInputFocused)
        router.pollForFrame()
        XCTAssertEqual(session.lastMove.padY, 1)

        // Focused text field inside the raid UI MUST suppress raid keys
        XCTAssertTrue(raidField.becomeFirstResponder())
        XCTAssertTrue(router.isInRaidPresentation(raidField))
        XCTAssertTrue(router.isTextInputFocused)
        router.pollForFrame()
        XCTAssertEqual(session.lastMove.padY, 0)

        // Ending editing in the raid field restores raid keys
        raidField.resignFirstResponder()
        XCTAssertFalse(router.isTextInputFocused)
        simulatedAxes = (0, 0, 1)
        router.pollForFrame()
        XCTAssertEqual(session.lastMove.strafe, 1)
    }
}
