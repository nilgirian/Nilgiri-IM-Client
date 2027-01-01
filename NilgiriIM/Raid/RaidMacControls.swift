import GameController
import SwiftUI
import UIKit

/// Mac-only ("Designed for iPad") raid controls. Nothing here is installed
/// unless the iOS app is running on a Mac, so iPhone and iPad are unchanged.
///
/// - Trackpad two-finger scroll orbits the camera (see `RaidViewport`).
/// - Arrow keys: Up forward, Down backward, Left/Right turn.
/// - X strafes left, Y strafes right.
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
        case .keyboardX: return .strafeLeft
        case .keyboardY: return .strafeRight
        default: return nil
        }
    }

    static func key(for keyCode: GCKeyCode) -> Key? {
        switch keyCode {
        case .upArrow: return .forward
        case .downArrow: return .backward
        case .leftArrow: return .turnLeft
        case .rightArrow: return .turnRight
        case .keyX: return .strafeLeft
        case .keyY: return .strafeRight
        default: return nil
        }
    }
}

/// Invisible first-responder view that receives hardware key presses on a Mac.
/// Presses are used rather than `GCKeyboard` polling so a focused text field
/// (command input, chat, join sheet) keeps its own keys: UIKit delivers presses
/// to the first responder, and this view gives up first responder while any
/// text input is editing.
final class RaidMacKeyCaptureView: UIView {
    var onAxesChange: ((_ padX: Double, _ padY: Double, _ strafe: Double) -> Void)?
    private(set) var state = RaidMacKeyState()
    private var observers: [NSObjectProtocol] = []
    private var textInputEditing = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UITextField.textDidBeginEditingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.textInputDidBegin() }
        })
        observers.append(center.addObserver(forName: UITextView.textDidBeginEditingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.textInputDidBegin() }
        })
        observers.append(center.addObserver(forName: UITextField.textDidEndEditingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.textInputDidEnd() }
        })
        observers.append(center.addObserver(forName: UITextView.textDidEndEditingNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.textInputDidEnd() }
        })
        for name in [UIApplication.willResignActiveNotification, UIApplication.didEnterBackgroundNotification, UIWindow.didResignKeyNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.releaseAllKeys() }
            })
        }
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.claimFocusIfIdle() }
        })
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    deinit {
        for observer in observers {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    override var canBecomeFirstResponder: Bool { true }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            releaseAllKeys()
        } else {
            claimFocusIfIdle()
        }
    }

    override func resignFirstResponder() -> Bool {
        let resigned = super.resignFirstResponder()
        if resigned {
            releaseAllKeys()
        }
        return resigned
    }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = handle(presses, pressed: true)
        if !unhandled.isEmpty {
            super.pressesBegan(unhandled, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = handle(presses, pressed: false)
        if !unhandled.isEmpty {
            super.pressesEnded(unhandled, with: event)
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        let unhandled = handle(presses, pressed: false)
        if !unhandled.isEmpty {
            super.pressesCancelled(unhandled, with: event)
        }
    }

    /// Returns the presses this view does not handle.
    private func handle(_ presses: Set<UIPress>, pressed: Bool) -> Set<UIPress> {
        var unhandled: Set<UIPress> = []
        var changed = false
        for press in presses {
            guard let keyCode = press.key?.keyCode, let key = RaidMacKeyState.key(for: keyCode) else {
                unhandled.insert(press)
                continue
            }
            if state.held.contains(key) != pressed {
                state.set(key, pressed: pressed)
                changed = true
            }
        }
        if changed {
            publish()
        }
        return unhandled
    }

    private func publish() {
        let axes = state.axes
        onAxesChange?(axes.padX, axes.padY, axes.strafe)
    }

    func releaseAllKeys() {
        guard !state.isIdle else { return }
        state.clear()
        publish()
    }

    private func textInputDidBegin() {
        textInputEditing = true
        releaseAllKeys()
    }

    private func textInputDidEnd() {
        textInputEditing = false
        // Let UIKit finish moving focus before taking it back.
        DispatchQueue.main.async { [weak self] in
            self?.claimFocusIfIdle()
        }
    }

    private func claimFocusIfIdle() {
        guard window != nil, !isFirstResponder, !textInputEditing else { return }
        if Self.textInputIsFirstResponder(in: window) { return }
        becomeFirstResponder()
    }

    private static func textInputIsFirstResponder(in view: UIView?) -> Bool {
        guard let view else { return false }
        if view.isFirstResponder {
            return view is UITextInput
        }
        return view.subviews.contains { textInputIsFirstResponder(in: $0) }
    }
}

/// SwiftUI wrapper that installs the Mac key capture view only on a Mac.
struct RaidMacKeyboardControls: UIViewRepresentable {
    @ObservedObject var session: RaidSession

    func makeUIView(context: Context) -> RaidMacKeyCaptureView {
        let view = RaidMacKeyCaptureView()
        let session = session
        view.onAxesChange = { padX, padY, strafe in
            session.setMacKeyboardMove(padX: padX, padY: padY, strafe: strafe)
        }
        return view
    }

    func updateUIView(_ view: RaidMacKeyCaptureView, context: Context) {
        let session = session
        view.onAxesChange = { padX, padY, strafe in
            session.setMacKeyboardMove(padX: padX, padY: padY, strafe: strafe)
        }
    }

    static func dismantleUIView(_ view: RaidMacKeyCaptureView, coordinator: ()) {
        view.releaseAllKeys()
        view.onAxesChange = nil
    }
}
