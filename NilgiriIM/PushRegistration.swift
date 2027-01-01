import Foundation
import UIKit
import UserNotifications

enum PushRegistration {
    private static var pendingHex: String?
    private static var pendingEnv: String?

    @MainActor
    static func request(session: IMSession) async {
        let center = UNUserNotificationCenter.current()
        do {
            let ok = try await center.requestAuthorization(options: [.alert, .badge, .sound])
            guard ok else { return }
            UIApplication.shared.registerForRemoteNotifications()
            await flush(session: session)
        } catch {
            session.status = error.localizedDescription
        }
    }

    @MainActor
    static func flush(session: IMSession) async {
        guard session.token != nil, let hex = pendingHex, let env = pendingEnv else { return }
        await session.registerDevice(token: hex, environment: env)
    }

    static func hex(_ token: Data) -> String {
        token.map { String(format: "%02x", $0) }.joined()
    }

    /// The APNs token already delivered to this process, if registration has finished.
    static func currentDevice() -> (hex: String, environment: String)? {
        guard let pendingHex, let pendingEnv, pendingHex.isEmpty == false else { return nil }
        return (pendingHex, pendingEnv)
    }

    fileprivate static func remember(hex: String, environment: String) {
        pendingHex = hex
        pendingEnv = environment
    }
}

final class AppDelegate: UIResponder, UIApplicationDelegate {
    static var session: IMSession?
    /// Login and character creation set this to portrait on iPhone. The transcript restores `.all`.
    static var orientationLock: UIInterfaceOrientationMask = .all

    func application(
        _ application: UIApplication,
        supportedInterfaceOrientationsFor window: UIWindow?
    ) -> UIInterfaceOrientationMask {
        AppDelegate.orientationLock
    }

    /// The transcript and login screens are black with `.preferredColorScheme(.dark)`.
    /// SwiftUI has no keyboard modifier, so the text fields pick up a dark keyboard here.
    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        UITextField.appearance().keyboardAppearance = .dark
        return true
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        #if DEBUG
        let env = "sandbox"
        #else
        let env = "production"
        #endif
        let hex = PushRegistration.hex(deviceToken)
        PushRegistration.remember(hex: hex, environment: env)
        Task { @MainActor in
            guard let session = AppDelegate.session else { return }
            await PushRegistration.flush(session: session)
        }
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        Task { @MainActor in
            AppDelegate.session?.status = "Push token failed: \(error.localizedDescription)"
        }
    }

    // Mac-only raid fallback: if SwiftUI's hosting controller shifts first responder
    // away from RaidMacKeyCaptureController, consuming handled keys here prevents
    // macOS from playing the unhandled-key beep.
    override var keyCommands: [UIKeyCommand]? {
        guard RaidMacControls.isRunningOnMac else { return super.keyCommands }
        let raidCommands = RaidMacKeyboardRouter.shared.activeKeyCommands(
            action: #selector(raidHandleMacKeyCommand(_:))
        )
        if raidCommands.isEmpty {
            return super.keyCommands
        }
        return (super.keyCommands ?? []) + raidCommands
    }

    @objc func raidHandleMacKeyCommand(_ sender: UIKeyCommand) {}

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard RaidMacControls.isRunningOnMac else {
            super.pressesBegan(presses, with: event)
            return
        }
        let unhandled = RaidMacKeyboardRouter.shared.handlePresses(presses, pressed: true)
        if !unhandled.isEmpty {
            super.pressesBegan(unhandled, with: event)
        }
    }

    override func pressesChanged(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard RaidMacControls.isRunningOnMac else {
            super.pressesChanged(presses, with: event)
            return
        }
        let unhandled = RaidMacKeyboardRouter.shared.handlePresses(presses, pressed: nil)
        if !unhandled.isEmpty {
            super.pressesChanged(unhandled, with: event)
        }
    }

    override func pressesEnded(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard RaidMacControls.isRunningOnMac else {
            super.pressesEnded(presses, with: event)
            return
        }
        let unhandled = RaidMacKeyboardRouter.shared.handlePresses(presses, pressed: false)
        if !unhandled.isEmpty {
            super.pressesEnded(unhandled, with: event)
        }
    }

    override func pressesCancelled(_ presses: Set<UIPress>, with event: UIPressesEvent?) {
        guard RaidMacControls.isRunningOnMac else {
            super.pressesCancelled(presses, with: event)
            return
        }
        let unhandled = RaidMacKeyboardRouter.shared.handlePresses(presses, pressed: false)
        if !unhandled.isEmpty {
            super.pressesCancelled(unhandled, with: event)
        }
    }
}
