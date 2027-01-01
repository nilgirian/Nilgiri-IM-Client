import GameController
import UIKit
import XCTest
@testable import NilgiriIM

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
}
