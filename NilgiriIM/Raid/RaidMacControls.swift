import GameController
import SwiftUI
import UIKit

/// Mac-only ("Designed for iPad") raid controls. Nothing here is installed
/// unless the iOS app is running on a Mac, so iPhone and iPad are unchanged.
///
/// - Trackpad two-finger scroll orbits the camera (see `RaidViewport`).
/// - Arrow keys: Up forward, Down backward, Left/Right turn.
/// - Z strafes left, X strafes right.
enum RaidMacControls {
    static var isRunningOnMac: Bool {
        let info = ProcessInfo.processInfo
        return info.isiOSAppOnMac || info.isMacCatalystApp
    }
}

/// Held-key state for the Mac keyboard. Pure so it can be unit tested.
struct RaidMacKeyState: Equatable {
    enum Key: Hashable {
        case forward, backward, turnLeft, turnRight, strafeLeft, strafeRight
    }

    private(set) var held: Set<Key> = []

    var isIdle: Bool { held.isEmpty }

    /// `padX > 0` turns right, `padY > 0` walks forward, `strafe > 0` strafes right.
    var axes: (padX: Double, padY: Double, strafe: Double) {
        var padX = 0.0
        var padY = 0.0
        var strafe = 0.0
        if held.contains(.turnRight) { padX += 1 }
        if held.contains(.turnLeft) { padX -= 1 }
        if held.contains(.forward) { padY += 1 }
        if held.contains(.backward) { padY -= 1 }
        if held.contains(.strafeRight) { strafe += 1 }
        if held.contains(.strafeLeft) { strafe -= 1 }
        return (padX, padY, strafe)
    }

    mutating func set(_ key: Key, pressed: Bool) {
        if pressed {
            held.insert(key)
        } else {
            held.remove(key)
        }
    }

    mutating func clear() {
        held.removeAll()
    }

    static func key(for keyCode: UIKeyboardHIDUsage) -> Key? {
        switch keyCode {
        case .keyboardUpArrow: return .forward
        case .keyboardDownArrow: return .backward
        case .keyboardLeftArrow: return .turnLeft
        case .keyboardRightArrow: return .turnRight
        case .keyboardZ: return .strafeLeft
        case .keyboardX: return .strafeRight
        default: return nil
        }
    }

    static func key(for keyCode: GCKeyCode) -> Key? {
        switch keyCode {
        case .upArrow: return .forward
        case .downArrow: return .backward
        case .leftArrow: return .turnLeft
        case .rightArrow: return .turnRight
        case .keyZ: return .strafeLeft
        case .keyX: return .strafeRight
        default: return nil
        }
    }

    /// Snapshot live held keys from GameController's coalesced keyboard.
    /// Command-held chords (e.g. Cmd+Z, Cmd+X) are ignored so system shortcuts stay intact.
    static func fromGCKeyboard(_ input: GCKeyboardInput) -> RaidMacKeyState {
        if input.button(forKeyCode: .leftGUI)?.isPressed == true
            || input.button(forKeyCode: .rightGUI)?.isPressed == true {
            return RaidMacKeyState()
        }
        var state = RaidMacKeyState()
        if input.button(forKeyCode: .upArrow)?.isPressed == true { state.set(.forward, pressed: true) }
        if input.button(forKeyCode: .downArrow)?.isPressed == true { state.set(.backward, pressed: true) }
        if input.button(forKeyCode: .leftArrow)?.isPressed == true { state.set(.turnLeft, pressed: true) }
        if input.button(forKeyCode: .rightArrow)?.isPressed == true { state.set(.turnRight, pressed: true) }
        if input.button(forKeyCode: .keyZ)?.isPressed == true { state.set(.strafeLeft, pressed: true) }
        if input.button(forKeyCode: .keyX)?.isPressed == true { state.set(.strafeRight, pressed: true) }
        return state
    }

    /// Priority `UIKeyCommand`s that claim the raid movement keys before the UIKit
    /// focus system or macOS unhandled-key beep can intercept them.
    static func makeKeyCommands(action: Selector) -> [UIKeyCommand] {
        let inputs = [
            UIKeyCommand.inputUpArrow,
            UIKeyCommand.inputDownArrow,
            UIKeyCommand.inputLeftArrow,
            UIKeyCommand.inputRightArrow,
            "z",
            "x"
        ]
        return inputs.map { input in
            let command = UIKeyCommand(input: input, modifierFlags: [], action: action)
            command.wantsPriorityOverSystemBehavior = true
            return command
        }
    }
}

/// Coordinates Mac keyboard input across `GCKeyboard` (source of truth for held
/// keys), the raid's `UIViewController` responder, and `AppDelegate`'s responder
/// chain fallback (which suppresses macOS unhandled-key beeps even if SwiftUI's
/// hosting controller shifts first responder).
@MainActor
final class RaidMacKeyboardRouter {
    static let shared = RaidMacKeyboardRouter()

    private weak var activeSession: RaidSession?
    private weak var captureController: RaidMacKeyCaptureController?
    private var pressState = RaidMacKeyState()
    private var textInputEditing = false
    private var lastPublishedAxes: (padX: Double, padY: Double, strafe: Double) = (0, 0, 0)
    private var observers: [NSObjectProtocol] = []

    var isActive: Bool {
        RaidMacControls.isRunningOnMac && activeSession != nil
    }

    var isTextInputFocused: Bool {
        textInputEditing || Self.anyWindowHasTextInputFirstResponder()
    }

    private init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UITextField.textDidBeginEditingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.textInputEditing = true
                self?.releaseAllKeys()
            }
        })
        observers.append(center.addObserver(forName: UITextView.textDidBeginEditingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.textInputEditing = true
                self?.releaseAllKeys()
            }
        })
        observers.append(center.addObserver(forName: UITextField.textDidEndEditingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.textInputEditing = false
                self?.reclaimFirstResponderSoon()
            }
        })
        observers.append(center.addObserver(forName: UITextView.textDidEndEditingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.textInputEditing = false
                self?.reclaimFirstResponderSoon()
            }
        })
        for name in [
            UIApplication.willResignActiveNotification,
            UIApplication.didEnterBackgroundNotification,
            UIWindow.didResignKeyNotification
        ] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.releaseAllKeys()
                }
            })
        }
        for name in [
            UIApplication.didBecomeActiveNotification,
            UIWindow.didBecomeKeyNotification
        ] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.reclaimFirstResponderSoon()
                }
            })
        }
        observers.append(center.addObserver(forName: .GCKeyboardDidConnect, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.pollForFrame()
            }
        })
        observers.append(center.addObserver(forName: .GCKeyboardDidDisconnect, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.releaseAllKeys()
            }
        })
    }

    func attach(session: RaidSession, controller: RaidMacKeyCaptureController) {
        if activeSession === session && captureController === controller {
            return
        }
        activeSession = session
        captureController = controller
        pressState.clear()
        lastPublishedAxes = (0, 0, 0)
        // Wake GameController keyboard discovery right away.
        _ = GCKeyboard.coalesced
        reclaimFirstResponderSoon()
    }

    func detach(controller: RaidMacKeyCaptureController) {
        guard captureController === controller else { return }
        releaseAllKeys()
        activeSession = nil
        captureController = nil
    }

    /// Sample live keyboard state once per display-link frame.
    /// `GCKeyboard` is the source of truth whenever available so held keys stay
    /// accurate across focus changes and can never get stuck.
    func pollForFrame() {
        guard isActive else { return }
        if isTextInputFocused || UIApplication.shared.applicationState != .active {
            publish(padX: 0, padY: 0, strafe: 0)
            return
        }
        if let input = GCKeyboard.coalesced?.keyboardInput {
            let axes = RaidMacKeyState.fromGCKeyboard(input).axes
            publish(padX: axes.padX, padY: axes.padY, strafe: axes.strafe)
        } else {
            let axes = pressState.axes
            publish(padX: axes.padX, padY: axes.padY, strafe: axes.strafe)
        }
    }

    /// Consumes raid movement key presses so macOS does not play the unhandled-key
    /// beep, returning any presses that should continue up the responder chain.
    func handlePresses(_ presses: Set<UIPress>, pressed: Bool?) -> Set<UIPress> {
        guard isActive, !isTextInputFocused else { return presses }
        var unhandled: Set<UIPress> = []
        var sawHandled = false
        for press in presses {
            guard let uiKey = press.key else {
                unhandled.insert(press)
                continue
            }
            let modifiers = uiKey.modifierFlags
            if modifiers.contains(.command) || modifiers.contains(.control) || modifiers.contains(.alternate) {
                unhandled.insert(press)
                continue
            }
            guard let key = RaidMacKeyState.key(for: uiKey.keyCode) else {
                unhandled.insert(press)
                continue
            }
            sawHandled = true
            if let pressed {
                pressState.set(key, pressed: pressed)
            }
        }
        if sawHandled {
            pollForFrame()
        }
        return unhandled
    }

    func activeKeyCommands(action: Selector) -> [UIKeyCommand] {
        guard isActive, !isTextInputFocused else { return [] }
        return RaidMacKeyState.makeKeyCommands(action: action)
    }

    func releaseAllKeys() {
        pressState.clear()
        publish(padX: 0, padY: 0, strafe: 0)
    }

    func reclaimFirstResponderIfNeeded() {
        guard isActive, !isTextInputFocused, let controller = captureController else { return }
        guard controller.viewIfLoaded?.window != nil else { return }
        if !controller.isFirstResponder {
            controller.becomeFirstResponder()
        }
    }

    func reclaimFirstResponderSoon() {
        DispatchQueue.main.async { [weak self] in
            self?.reclaimFirstResponderIfNeeded()
        }
    }

    private func publish(padX: Double, padY: Double, strafe: Double) {
        if lastPublishedAxes.padX == padX
            && lastPublishedAxes.padY == padY
            && lastPublishedAxes.strafe == strafe {
            return
        }
        lastPublishedAxes = (padX, padY, strafe)
        activeSession?.setMacKeyboardMove(padX: padX, padY: padY, strafe: strafe)
    }

    private static func anyWindowHasTextInputFirstResponder() -> Bool {
        for scene in UIApplication.shared.connectedScenes {
            guard let windowScene = scene as? UIWindowScene else { continue }
            for window in windowScene.windows where window.isKeyWindow || !window.isHidden {
                if viewContainsTextInputFirstResponder(window) {
                    return true
                }
            }
        }
        return false
    }

    private static func viewContainsTextInputFirstResponder(_ view: UIView) -> Bool {
        if view.isFirstResponder {
            return view is UITextInput
        }
        for subview in view.subviews {
            if viewContainsTextInputFirstResponder(subview) {
                return true
            }
        }
        return false
    }
}

/// Invisible `UIViewController` embedded in `RaidView` on a Mac.
/// Unlike a bare 0x0 `UIView`, a view controller receives `viewDidAppear` after
/// `fullScreenCover` finishes presenting and can claim `keyCommands` and
/// `pressesBegan/Ended` directly in the responder chain.
final class RaidMacKeyCaptureController: UIViewController {
    override var canBecomeFirstResponder: Bool { true }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.isUserInteractionEnabled = false
        view.backgroundColor = .clear
    }

    override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        RaidMacKeyboardRouter.shared.reclaimFirstResponderIfNeeded()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            RaidMacKeyboardRouter.shared.reclaimFirstResponderIfNeeded()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        RaidMacKeyboardRouter.shared.releaseAllKeys()
    }

    override var keyCommands: [UIKeyCommand]? {
        RaidMacKeyboardRouter.shared.activeKeyCommands(action: #selector(raidHandleMacKeyCommand(_:)))
    }

    @objc func raidHandleMacKeyCommand(_ sender: UIKeyCommand) {
        // Consumed to prevent focus navigation and the macOS unhandled-key beep;
        // continuous held-key state is read from GCKeyboard / pressesBegan.
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = RaidMacKeyboardRouter.shared.handlePresses(presses, pressed: true)
        if !unhandled.isEmpty {
            super.pressesBegan(unhandled, with: event)
        }
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = RaidMacKeyboardRouter.shared.handlePresses(presses, pressed: nil)
        if !unhandled.isEmpty {
            super.pressesChanged(unhandled, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = RaidMacKeyboardRouter.shared.handlePresses(presses, pressed: false)
        if !unhandled.isEmpty {
            super.pressesEnded(unhandled, with: event)
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = RaidMacKeyboardRouter.shared.handlePresses(presses, pressed: false)
        if !unhandled.isEmpty {
            super.pressesCancelled(unhandled, with: event)
        }
    }
}

/// SwiftUI wrapper that installs the Mac key capture controller only on a Mac.
struct RaidMacKeyboardControls: UIViewControllerRepresentable {
    let session: RaidSession

    func makeUIViewController(context: Context) -> RaidMacKeyCaptureController {
        let controller = RaidMacKeyCaptureController()
        RaidMacKeyboardRouter.shared.attach(session: session, controller: controller)
        return controller
    }

    func updateUIViewController(_ controller: RaidMacKeyCaptureController, context: Context) {
        RaidMacKeyboardRouter.shared.attach(session: session, controller: controller)
    }

    static func dismantleUIViewController(_ controller: RaidMacKeyCaptureController, coordinator: ()) {
        RaidMacKeyboardRouter.shared.detach(controller: controller)
    }
}
