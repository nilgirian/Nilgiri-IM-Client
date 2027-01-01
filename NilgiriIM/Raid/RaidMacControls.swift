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

/// Sink for Mac keyboard movement axes. Conformed to by `RaidSession` and mockable in tests.
@MainActor
protocol RaidMacKeyboardSink: AnyObject {
    func setMacKeyboardMove(padX: Double, padY: Double, strafe: Double)
}

extension RaidSession: RaidMacKeyboardSink {}

/// Coordinates Mac keyboard input across `GCKeyboard` (source of truth for held
/// keys), the raid's `UIViewController` responder, and `AppDelegate`'s responder
/// chain fallback (which suppresses macOS unhandled-key beeps even if SwiftUI's
/// hosting controller shifts first responder).
@MainActor
final class RaidMacKeyboardRouter {
    static let shared = RaidMacKeyboardRouter()

    private let isRunningOnMacProvider: () -> Bool
    private let isApplicationActiveProvider: () -> Bool
    private let gcKeyboardAxesProvider: () -> (padX: Double, padY: Double, strafe: Double)?

    private weak var activeSession: RaidMacKeyboardSink?
    private weak var captureController: RaidMacKeyCaptureController?
    private weak var editingRaidTextView: UIView?
    private var pressState = RaidMacKeyState()
    private var lastPublishedAxes: (padX: Double, padY: Double, strafe: Double) = (0, 0, 0)
    private var observers: [NSObjectProtocol] = []

    var isActive: Bool {
        isRunningOnMacProvider() && activeSession != nil
    }

    /// True only when a text input belonging to the raid presentation itself
    /// (or a sheet presented over the raid) is currently first responder.
    /// The chat input field underneath the raid cover in `TranscriptView` never
    /// suppresses raid keys.
    var isTextInputFocused: Bool {
        if let view = editingRaidTextView {
            if view.window != nil && view.isFirstResponder && isInRaidPresentation(view) {
                return true
            }
            editingRaidTextView = nil
        }
        return raidPresentationHasTextInputFirstResponder()
    }

    init(
        isRunningOnMac: @escaping () -> Bool = { RaidMacControls.isRunningOnMac },
        isApplicationActive: @escaping () -> Bool = { UIApplication.shared.applicationState == .active },
        gcKeyboardAxes: @escaping () -> (padX: Double, padY: Double, strafe: Double)? = {
            GCKeyboard.coalesced?.keyboardInput.map { RaidMacKeyState.fromGCKeyboard($0).axes }
        }
    ) {
        self.isRunningOnMacProvider = isRunningOnMac
        self.isApplicationActiveProvider = isApplicationActive
        self.gcKeyboardAxesProvider = gcKeyboardAxes

        let center = NotificationCenter.default
        for name in [
            UITextField.textDidBeginEditingNotification,
            UITextView.textDidBeginEditingNotification
        ] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    self?.handleTextDidBeginEditing(note.object as? UIView)
                }
            })
        }
        for name in [
            UITextField.textDidEndEditingNotification,
            UITextView.textDidEndEditingNotification
        ] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    self?.handleTextDidEndEditing(note.object as? UIView)
                }
            })
        }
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

    deinit {
        let center = NotificationCenter.default
        for observer in observers {
            center.removeObserver(observer)
        }
    }

    func attach(session: RaidMacKeyboardSink, controller: RaidMacKeyCaptureController) {
        if activeSession === session && captureController === controller {
            return
        }
        if let previous = activeSession, previous !== session {
            previous.setMacKeyboardMove(padX: 0, padY: 0, strafe: 0)
        }
        activeSession = session
        captureController = controller
        editingRaidTextView = nil
        pressState.clear()
        lastPublishedAxes = (0, 0, 0)
        // Wake GameController keyboard discovery right away.
        _ = GCKeyboard.coalesced
        reclaimFirstResponderSoon()
    }

    func detach(controller: RaidMacKeyCaptureController) {
        guard captureController === controller else { return }
        editingRaidTextView = nil
        releaseAllKeys()
        activeSession = nil
        captureController = nil
    }

    /// Sample live keyboard state once per display-link frame.
    /// `GCKeyboard` is the source of truth whenever available so held keys stay
    /// accurate across focus changes and can never get stuck.
    func pollForFrame() {
        guard isActive else { return }
        if isTextInputFocused || !isApplicationActiveProvider() {
            publish(padX: 0, padY: 0, strafe: 0)
            return
        }
        if let axes = gcKeyboardAxesProvider() {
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

    private func handleTextDidBeginEditing(_ view: UIView?) {
        guard isActive, let view, isInRaidPresentation(view) else { return }
        editingRaidTextView = view
        releaseAllKeys()
    }

    private func handleTextDidEndEditing(_ view: UIView?) {
        if let view, editingRaidTextView === view {
            editingRaidTextView = nil
        } else if view == nil {
            editingRaidTextView = nil
        }
        guard isActive else { return }
        reclaimFirstResponderSoon()
    }

    /// Walks up `parent` (not `presentingViewController`) to the root VC of the
    /// raid `fullScreenCover`, excluding `TranscriptView` underneath it.
    private var raidRootViewController: UIViewController? {
        guard var vc: UIViewController = captureController else { return nil }
        while let parent = vc.parent {
            vc = parent
        }
        return vc
    }

    private func raidPresentationRootViews() -> [UIView] {
        guard let root = raidRootViewController else { return [] }
        var roots: [UIView] = []
        if let rootView = root.viewIfLoaded {
            roots.append(rootView)
        }
        var presented = root.presentedViewController
        while let current = presented {
            if let presentedView = current.viewIfLoaded {
                roots.append(presentedView)
            }
            presented = current.presentedViewController
        }
        return roots
    }

    func isInRaidPresentation(_ view: UIView) -> Bool {
        raidPresentationRootViews().contains { view.isDescendant(of: $0) }
    }

    private func raidPresentationHasTextInputFirstResponder() -> Bool {
        raidPresentationRootViews().contains { Self.viewContainsTextInputFirstResponder($0) }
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
