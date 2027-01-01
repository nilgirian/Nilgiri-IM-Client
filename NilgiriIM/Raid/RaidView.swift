import SwiftUI
import UIKit

/// Unobtrusive launch flag shared by login, the play screen, and RootView.
@MainActor
final class RaidLaunchStore: ObservableObject {
    static let logStore = RaidLogStore()
    @Published var presented = false
    /// Live handoff for the cover now on screen. Nil is the offline sandbox.
    @Published var handoff: RaidHandoffPayload?
    /// Host of the IM server this phone is using, for localhost `ws_url` rewrite.
    @Published var connectedIMHost: String?
    /// Recreates `RaidView` when a live handoff replaces the sandbox cover.
    @Published var presentationID = "sandbox"
    private var consumedHandoffs: Set<String> = []

    func open() {
        RaidBannerLedger.shared.setRaidPresented(true)
        Self.logStore.clear()
        handoff = nil
        presentationID = "sandbox"
        presented = true
        RaidOrientation.raidPresented(id: presentationID)
    }

    /// Open live raid mode from a `NILGIRI-RAID` handoff. Duplicate
    /// `(raid_id, join_token)` pairs are ignored so a replayed SSE line
    /// does not present the cover twice.
    @discardableResult
    func openLive(_ payload: RaidHandoffPayload, connectedIMHost: String?) -> Bool {
        let key = payload.dedupeKey
        if consumedHandoffs.contains(key) {
            return false
        }
        consumedHandoffs.insert(key)
        RaidBannerLedger.shared.setRaidPresented(true)
        Self.logStore.clear(ifDifferentFrom: payload.raidId)
        self.connectedIMHost = connectedIMHost
        handoff = payload
        presentationID = key
        presented = true
        RaidOrientation.raidPresented(id: presentationID)
        return true
    }

    func close() {
        RaidBannerLedger.shared.setRaidPresented(false)
        let closingID = presentationID
        presented = false
        handoff = nil
        presentationID = "sandbox"
        RaidOrientation.restorePlay(ifPresentationID: closingID)
    }

    /// Ignore a stale dismiss from an older raid session after a resume handoff already replaced it.
    func close(ifPresentationID id: String) {
        guard presentationID == id else { return }
        close()
    }
}

struct RaidLaunchButton: View {
    @EnvironmentObject private var raidLaunch: RaidLaunchStore

    var body: some View {
        Button("3D Raid Sandbox") {
            raidLaunch.open()
        }
        .font(.footnote)
        .foregroundStyle(Color(white: 0.55))
        .accessibilityHint("Opens the offline Room 1202 3D raid sandbox.")
    }
}

/// Landscape 3D raid: sandbox by default, with a live WebSocket join sheet.
struct RaidView: View {
    @EnvironmentObject private var raidLaunch: RaidLaunchStore
    @EnvironmentObject private var menu: ActionMenuStore
    @StateObject private var raid: RaidSession
    @StateObject private var keyboardPrefs = KeyboardHidePreferences()
    @State private var showLiveSheet = false
    @State private var actionSlotsOpenRequest = false
    /// Play-area frame for the right-edge action-menu swipe strip.
    @State private var playFrame: CGRect = .zero
    /// Presentation this view belongs to, so its disappearance cannot unlock a newer raid.
    @State private var orientationPresentationID = ""

    init(playerName: String, handoff: RaidHandoffPayload? = nil, connectedIMHost: String? = nil) {
        _raid = StateObject(
            wrappedValue: RaidSession(
                playerName: playerName,
                handoff: handoff,
                connectedIMHost: connectedIMHost
            )
        )
    }

    /// Raid equivalent of the transcript hilite: the targeted entity's keyword.
    /// Falls back to the last word of the short description so `hit` / `kick`
    /// still append `fido` / `spider` instead of a multi-word nameplate.
    private var raidTargetName: String? {
        guard let id = raid.world.targetedId, let entity = raid.world.entity(id: id) else {
            return nil
        }
        return entity.targetKeyword
    }

    /// Active camera look heading. North is the fixed START→boss spawn heading.
    private var compassNeedleRadians: Double {
        let playerFacing = raid.world.selfPlayer?.facing ?? 0
        let lookYaw = RaidMath.lockedCameraLookYaw(
            playerFacing: playerFacing,
            orbitYaw: raid.orbitYaw
        )
        return RaidMath.compassNeedleAngle(
            northHeading: raid.world.roomNorthHeading,
            cameraLookYaw: lookYaw
        )
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                RaidViewport(session: raid)
                    .ignoresSafeArea()

                if RaidMacControls.isRunningOnMac {
                    RaidMacKeyboardControls(session: raid)
                        .frame(width: 0, height: 0)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }

                VStack(spacing: 0) {
                    topBar
                    Spacer()
                    bottomChrome(width: geo.size.width)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)

                HStack(alignment: .bottom, spacing: 0) {
                    HStack(alignment: .bottom, spacing: 10) {
                        RaidDPad(cameraOrbitActive: raid.cameraOrbitActive) { padX, padY in
                            raid.setPadMove(padX: padX, padY: padY)
                        }
                        RaidCameraOrbitButton(
                            active: raid.cameraOrbitActive,
                            onSingleTap: { raid.toggleCameraOrbit() },
                            onDoubleTap: { raid.resetCamera() }
                        )
                    }
                    .padding(.leading, 16)
                    .padding(.bottom, 78)
                    Spacer()
                    HotButtonStack(
                        buttons: menu.buttons,
                        target: raidTargetName,
                        hideLabels: keyboardPrefs.hideHotButtonLabels,
                        maxHeight: max(0, geo.size.height - 160)
                    ) { button in
                        sendHotButton(button)
                    }
                }
                .padding(.bottom, 8)
                .frame(maxHeight: .infinity, alignment: .bottom)
            }
            .background {
                GeometryReader { proxy in
                    Color.clear
                        .onAppear { playFrame = proxy.frame(in: .global) }
                        .onChange(of: proxy.frame(in: .global)) { _, frame in
                            playFrame = frame
                        }
                }
                .allowsHitTesting(false)
            }
            .overlay {
                ActionSlotsDrawer(
                    menu: menu,
                    openRequest: $actionSlotsOpenRequest,
                    logFrame: playFrame,
                    hilitedWord: raidTargetName,
                    onOpenChange: { _ in },
                    onSend: { text in
                        raid.command(text)
                    },
                    flushTrailingEdge: true
                )
            }
            .overlay {
                // Nilgiri-Raid #26: death / XP / level banners, same styling as chat.
                RaidBannerOverlay(raid: raid)
            }
            .overlay(alignment: .topLeading) {
                RaidCompass(needleRadians: compassNeedleRadians)
                    .padding(.top, 52)
                    .padding(.leading, 16)
                    .allowsHitTesting(false)
            }
            .overlay(alignment: .topTrailing) {
                RaidStrafeButtons { strafe in
                    raid.setStrafe(strafe)
                }
                .padding(.top, 52)
                .padding(.trailing, 52)
            }
            .accessibilityAction(named: Text("Action buttons")) {
                actionSlotsOpenRequest.toggle()
            }
        }
        .background(Color.black)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            let currentID = raidLaunch.presentationID
            orientationPresentationID = currentID
            RaidOrientation.raidPresented(id: currentID)
            reloadPlayPreferences()
            raid.onDismiss = {
                raidLaunch.close(ifPresentationID: currentID)
            }
        }
        .onDisappear {
            raid.setStrafe(0)
            raid.setMacKeyboardMove(padX: 0, padY: 0, strafe: 0)
            raid.shutdown()
            RaidOrientation.restorePlay(ifPresentationID: orientationPresentationID)
        }
        .sheet(isPresented: $showLiveSheet) {
            RaidLiveJoinSheet(raid: raid)
        }
        .preferredColorScheme(.dark)
    }

    /// Same join as a play-screen hot button: action text, plus the target when one is set.
    private func sendHotButton(_ button: HotButton) {
        guard let text = ActionShortcut.command(text: button.text, target: raidTargetName) else { return }
        raid.command(text)
    }

    /// Load the same per-character hot buttons, action items, colours, and Matrix Mode
    /// the play screen uses. Factory defaults stay only when this character never saved lists.
    private func reloadPlayPreferences() {
        CharacterPreferenceScope.adopt(raid.playerName)
        keyboardPrefs.reload()
        MatrixMode.shared.reload()
        menu.reload()
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button("Close") {
                raid.dismiss()
            }
            .buttonStyle(RaidChromeButtonStyle())

            Text(raid.status)
                .font(.caption.monospaced())
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(1)

            Spacer()

            if let player = raid.world.selfPlayer {
                HStack(spacing: 8) {
                    Text(hpLine(player))
                    Text(manaLine(player))
                }
                .font(.caption.monospaced())
                .foregroundStyle(.white.opacity(0.85))
            }

            Button(raid.cameraMode == .thirdPerson ? "1st" : "3rd") {
                raid.toggleCamera()
            }
            .buttonStyle(RaidChromeButtonStyle())
            .accessibilityLabel(raid.cameraMode == .thirdPerson ? "Switch to first person" : "Switch to third person")

            if raid.autoJoined == false {
                Button(raid.mode == .sandbox ? "Live" : "Sandbox") {
                    if raid.mode == .sandbox {
                        showLiveSheet = true
                    } else {
                        raid.startSandbox()
                    }
                }
                .buttonStyle(RaidChromeButtonStyle())
            }

            Button {
                raid.showKeyboard.toggle()
            } label: {
                Image(systemName: "keyboard")
            }
            .buttonStyle(RaidChromeButtonStyle())
            .accessibilityLabel("Toggle command keyboard")
        }
    }

    private func bottomChrome(width: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            if raid.showKeyboard {
                HStack {
                    TextField("command", text: $raid.commandText)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.send)
                        .onSubmit { raid.submitCommand() }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.55))
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                    Button("Send") {
                        raid.submitCommand()
                    }
                    .buttonStyle(RaidChromeButtonStyle())
                }
            }

            ScrollViewReader { proxy in
                ScrollView(.vertical, showsIndicators: true) {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(raid.logLines.enumerated()), id: \.offset) { idx, line in
                            Ansi.text(line, fontSize: 11, columns: 80)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .id(idx)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                }
                .frame(maxWidth: min(width * 0.62, 520), minHeight: 54, maxHeight: 82, alignment: .leading)
                .background(Color.black.opacity(0.55))
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .defaultScrollAnchor(.bottom)
                .onAppear {
                    if !raid.logLines.isEmpty {
                        proxy.scrollTo(raid.logLines.count - 1, anchor: .bottom)
                    }
                }
                .onChange(of: raid.logLines) { _, lines in
                    if !lines.isEmpty {
                        proxy.scrollTo(lines.count - 1, anchor: .bottom)
                    }
                }
                .overlay(alignment: .topLeading) {
                    if let connectionStatus = raid.connectionStatus {
                        HStack(spacing: 6) {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(.white)
                            Text(connectionStatus)
                                .font(.system(size: 11))
                                .foregroundStyle(.white)
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.black.opacity(0.55))
                        .clipShape(RoundedRectangle(cornerRadius: 6))
                        .fixedSize()
                        .alignmentGuide(.top) { dimensions in dimensions[.bottom] + 4 }
                        .allowsHitTesting(false)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func hpLine(_ player: RaidEntity) -> String {
        let hp = Int(player.hp ?? 0)
        let maxHp = Int(player.maxHp ?? 0)
        return "HP \(hp)/\(maxHp)"
    }

    private func manaLine(_ player: RaidEntity) -> String {
        let mana = Int(player.mana ?? 0)
        let maxMana = Int(player.maxMana ?? 0)
        return "Mana \(mana)/\(maxMana)"
    }
}

private struct RaidLiveJoinSheet: View {
    @ObservedObject var raid: RaidSession
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section("Raid Service") {
                    TextField("Host", text: $raid.liveHost)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField("Join token", text: $raid.liveToken)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section {
                    Button("Connect") {
                        raid.connectLive()
                        dismiss()
                    }
                } footer: {
                    Text("Connects to ws://host:4101, then sends auth with the one-time join token.")
                }
            }
            .navigationTitle("Live Raid")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium])
    }
}

private struct RaidChromeButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.caption.weight(.semibold))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Color.white.opacity(configuration.isPressed ? 0.28 : 0.16))
            .foregroundStyle(.white)
            .clipShape(RoundedRectangle(cornerRadius: 8))
    }
}

/// Press-and-hold lateral strafe. Left / Right never turn the player.
/// UIKit touch-down fires on `touchesBegan` with no SwiftUI gesture delay.
private struct RaidStrafeButtons: View {
    var onChange: (Double) -> Void
    @State private var leftHeld = false
    @State private var rightHeld = false

    var body: some View {
        HStack(spacing: 8) {
            RaidImmediateHoldButton(
                systemName: "chevron.left",
                held: leftHeld,
                accessibilityLabel: "Strafe left"
            ) { holding in
                leftHeld = holding
                emit(left: holding, right: rightHeld)
            }
            .frame(width: 40, height: 40)
            RaidImmediateHoldButton(
                systemName: "chevron.right",
                held: rightHeld,
                accessibilityLabel: "Strafe right"
            ) { holding in
                rightHeld = holding
                emit(left: leftHeld, right: holding)
            }
            .frame(width: 40, height: 40)
        }
        .onDisappear {
            leftHeld = false
            rightHeld = false
            onChange(0)
        }
    }

    private func emit(left: Bool, right: Bool) {
        var value = 0.0
        if right { value += 1 }
        if left { value -= 1 }
        onChange(value)
    }
}

/// Immediate press-and-hold control. `touchesBegan` reports down on contact.
private struct RaidImmediateHoldButton: UIViewRepresentable {
    var systemName: String
    var held: Bool
    var accessibilityLabel: String
    var onPressChanged: (Bool) -> Void

    func makeUIView(context: Context) -> RaidImmediateHoldView {
        let view = RaidImmediateHoldView()
        view.isMultipleTouchEnabled = true
        view.onPressChanged = onPressChanged
        view.apply(systemName: systemName, held: held, accessibilityLabel: accessibilityLabel)
        return view
    }

    func updateUIView(_ view: RaidImmediateHoldView, context: Context) {
        view.isMultipleTouchEnabled = true
        view.onPressChanged = onPressChanged
        view.apply(systemName: systemName, held: held, accessibilityLabel: accessibilityLabel)
    }
}

/// UIView that reports press state from raw touches, skipping gesture recognizers.
final class RaidImmediateHoldView: UIView {
    var onPressChanged: ((Bool) -> Void)?
    private let iconView = UIImageView()
    private var tracking = false

    override init(frame: CGRect) {
        super.init(frame: frame)
        translatesAutoresizingMaskIntoConstraints = false
        isMultipleTouchEnabled = true
        isExclusiveTouch = false
        isUserInteractionEnabled = true
        isAccessibilityElement = true
        accessibilityTraits = .button
        accessibilityHint = "Hold to sidestep without turning."
        layer.cornerRadius = 10
        layer.masksToBounds = true
        iconView.contentMode = .center
        iconView.translatesAutoresizingMaskIntoConstraints = false
        addSubview(iconView)
        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: 40),
            heightAnchor.constraint(equalToConstant: 40),
            iconView.centerXAnchor.constraint(equalTo: centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
        apply(systemName: "chevron.left", held: false, accessibilityLabel: "Strafe")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: 40, height: 40)
    }

    func apply(systemName: String, held: Bool, accessibilityLabel: String) {
        let symbol = UIImage.SymbolConfiguration(pointSize: 16, weight: .semibold)
        iconView.image = UIImage(systemName: systemName, withConfiguration: symbol)
        iconView.tintColor = held ? .black : .white
        backgroundColor = held
            ? .systemYellow
            : UIColor.white.withAlphaComponent(0.16)
        layer.borderColor = (held ? UIColor.systemYellow : UIColor.white.withAlphaComponent(0.35)).cgColor
        layer.borderWidth = held ? 2 : 1
        self.accessibilityLabel = accessibilityLabel
        if held {
            accessibilityTraits.insert(.selected)
        } else {
            accessibilityTraits.remove(.selected)
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if tracking == false {
            tracking = true
            onPressChanged?(true)
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        endTrackingIfIdle(event)
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        endTrackingIfIdle(event)
    }

    private func endTrackingIfIdle(_ event: UIEvent?) {
        let remaining = event?.touches(for: self)?.contains {
            $0.phase != .ended && $0.phase != .cancelled
        } ?? false
        guard tracking, remaining == false else { return }
        tracking = false
        onPressChanged?(false)
    }
}

/// Compact HUD compass. North is the boss end of the room; the needle tracks camera look.
private struct RaidCompass: View {
    var needleRadians: Double
    private let size: CGFloat = 50

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.black.opacity(0.48))
            Circle()
                .stroke(Color.white.opacity(0.38), lineWidth: 1)

            ZStack {
                Capsule()
                    .fill(Color.white.opacity(0.55))
                    .frame(width: 3.5, height: 13)
                    .offset(y: 9)
                RaidCompassNeedle()
                    .fill(Color.red)
                    .frame(width: 11, height: 16)
                    .offset(y: -8)
                Text("N")
                    .font(.system(size: 8, weight: .bold))
                    .foregroundStyle(.white)
                    .offset(y: -18)
            }
            .rotationEffect(.radians(needleRadians))
        }
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Compass")
        .accessibilityHint("North points toward the boss end of the room.")
    }
}

/// Upward-pointing triangle used as the red North needle.
private struct RaidCompassNeedle: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.midX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Compact camera-orbit toggle. Highlighted means the D-pad moves the camera.
/// Single tap toggles orbit; a second tap within 0.32s resets the camera.
private struct RaidCameraOrbitButton: View {
    var active: Bool
    var onSingleTap: () -> Void
    var onDoubleTap: () -> Void
    @State private var lastTapAt: Date?

    var body: some View {
        Image(systemName: "camera.fill")
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(active ? Color.black : Color.white)
            .frame(width: 40, height: 40)
            .background(active ? Color.yellow : Color.white.opacity(0.16))
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(active ? Color.yellow : Color.white.opacity(0.35), lineWidth: active ? 2 : 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .contentShape(RoundedRectangle(cornerRadius: 10))
            .onTapGesture {
                let now = Date()
                if let lastTapAt, now.timeIntervalSince(lastTapAt) <= 0.32 {
                    onDoubleTap()
                    self.lastTapAt = nil
                } else {
                    onSingleTap()
                    lastTapAt = now
                }
            }
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(active ? "Lock camera" : "Move camera")
            .accessibilityAddTraits(active ? .isSelected : [])
            .accessibilityHint("Tap to orbit the camera. Double tap to reset the active camera.")
            .accessibilityAction {
                onSingleTap()
            }
    }
}

/// Lower-left analog pad. Reports a continuous pad vector while held.
/// Uses raw UIKit touch tracking (like `RaidImmediateHoldView`) so mouse drags
/// on Mac ("Designed for iPad") and finger holds never stutter or drop during
/// 60 Hz SwiftUI updates or superview gesture arbitration.
private struct RaidDPad: UIViewRepresentable {
    var cameraOrbitActive: Bool
    var onChange: (Double, Double) -> Void

    func makeUIView(context: Context) -> RaidDPadView {
        let view = RaidDPadView()
        view.onChange = onChange
        view.accessibilityLabel = cameraOrbitActive ? "Camera" : "Move"
        return view
    }

    func updateUIView(_ view: RaidDPadView, context: Context) {
        view.onChange = onChange
        view.accessibilityLabel = cameraOrbitActive ? "Camera" : "Move"
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: RaidDPadView, context: Context) -> CGSize? {
        CGSize(width: 118, height: 118)
    }

    static func dismantleUIView(_ view: RaidDPadView, coordinator: ()) {
        view.resetTracking()
        view.onChange = nil
    }
}

/// Raw-touch UIKit analog pad. Tracks a single `UITouch` directly from
/// `touchesBegan` through `touchesEnded` without SwiftUI gesture churn.
final class RaidDPadView: UIView {
    var onChange: ((Double, Double) -> Void)?
    private let padSize: CGFloat = 118
    private let knobSize: CGFloat = 46
    private let knobView = UIView()
    private var activeTouch: UITouch?

    override init(frame: CGRect) {
        super.init(frame: CGRect(origin: frame.origin, size: CGSize(width: 118, height: 118)))
        translatesAutoresizingMaskIntoConstraints = false
        isMultipleTouchEnabled = false
        isExclusiveTouch = false
        isUserInteractionEnabled = true
        isAccessibilityElement = true
        backgroundColor = UIColor.white.withAlphaComponent(0.12)
        layer.cornerRadius = padSize / 2
        layer.borderColor = UIColor.white.withAlphaComponent(0.35).cgColor
        layer.borderWidth = 1

        knobView.isUserInteractionEnabled = false
        knobView.backgroundColor = UIColor.white.withAlphaComponent(0.35)
        knobView.frame = CGRect(x: 0, y: 0, width: knobSize, height: knobSize)
        knobView.layer.cornerRadius = knobSize / 2
        knobView.center = CGPoint(x: padSize / 2, y: padSize / 2)
        addSubview(knobView)

        NSLayoutConstraint.activate([
            widthAnchor.constraint(equalToConstant: padSize),
            heightAnchor.constraint(equalToConstant: padSize)
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override var intrinsicContentSize: CGSize {
        CGSize(width: padSize, height: padSize)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(bounds.width, bounds.height) / 2
        if activeTouch == nil {
            knobView.center = CGPoint(x: bounds.midX, y: bounds.midY)
        }
    }

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        let dx = point.x - bounds.midX
        let dy = point.y - bounds.midY
        let r = min(bounds.width, bounds.height) / 2
        return dx * dx + dy * dy <= r * r
    }

    override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        // Never let an ancestor pan/tap recognizer steal an active pad drag.
        false
    }

    override func willMove(toWindow newWindow: UIWindow?) {
        super.willMove(toWindow: newWindow)
        if newWindow == nil {
            resetTracking()
        }
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        if RaidMacControls.isRunningOnMac {
            RaidMacKeyboardRouter.shared.reclaimFirstResponderIfNeeded()
        }
        guard activeTouch == nil, let touch = touches.first else { return }
        activeTouch = touch
        update(for: touch)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let activeTouch, touches.contains(activeTouch) else { return }
        update(for: activeTouch)
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let activeTouch, touches.contains(activeTouch) else { return }
        resetTracking()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard let activeTouch, touches.contains(activeTouch) else { return }
        resetTracking()
    }

    func resetTracking() {
        let wasTracking = activeTouch != nil
        activeTouch = nil
        knobView.center = CGPoint(x: bounds.midX, y: bounds.midY)
        if wasTracking {
            onChange?(0, 0)
        }
    }

    private func update(for touch: UITouch) {
        let location = touch.location(in: self)
        let centerX = bounds.midX
        let centerY = bounds.midY
        let radius = max(1, (min(bounds.width, bounds.height) - knobSize) / 2)
        var dx = location.x - centerX
        var dy = location.y - centerY
        let length = hypot(dx, dy)
        if length > radius, length > 0 {
            dx = dx / length * radius
            dy = dy / length * radius
        }
        knobView.center = CGPoint(x: centerX + dx, y: centerY + dy)
        // padX > 0 is Right on the pad; padY > 0 is Up. Session maps
        // those axes to player steering or camera orbit.
        onChange?(Double(dx / radius), Double(-dy / radius))
    }
}


/// Nilgiri-Raid #26. YOU ARE DEAD! (red) and +N XP! / LEVEL! (yellow)
/// over the 3D raid, reusing the chat DeathFlash / AwardFlash styling and
/// timing: held two seconds, then faded over 0.8 s; awards play one at a time.
/// Never takes taps. Ids already current when the view appears (a recreated
/// raid view) are not replayed.
private struct RaidBannerOverlay: View {
    @ObservedObject var raid: RaidSession
    @State private var deathShown = false
    @State private var deathOpacity = 0.0
    @State private var deathTask: Task<Void, Never>?
    @State private var awardShown = false
    @State private var awardOpacity = 0.0
    @State private var awardText = ""
    @State private var awardQueue: [String] = []
    @State private var awardPlaying = false
    @State private var awardGeneration = 0
    @State private var awardTask: Task<Void, Never>?
    @State private var seenDeath = 0
    @State private var seenPulse = 0

    var body: some View {
        ZStack {
            if deathShown {
                DeathFlash(opacity: deathOpacity)
            }
            if awardShown {
                AwardFlash(message: awardText, opacity: awardOpacity)
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .onAppear {
            seenDeath = raid.deathBannerID
            seenPulse = raid.progressPulse?.id ?? 0
        }
        .onChange(of: raid.deathBannerID) { _, id in
            guard id > seenDeath else { return }
            seenDeath = id
            playDeath()
        }
        .onChange(of: raid.progressPulse) { _, pulse in
            guard let pulse, pulse.id > seenPulse else { return }
            seenPulse = pulse.id
            awardQueue.append(contentsOf: pulse.messages)
            playAwards()
        }
        .onDisappear {
            deathTask?.cancel()
            awardTask?.cancel()
            awardGeneration += 1
        }
    }

    private func playDeath() {
        deathTask?.cancel()
        deathShown = true
        withAnimation(.none) { deathOpacity = 1 }
        deathTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2))
            guard Task.isCancelled == false else { return }
            withAnimation(.easeOut(duration: 0.8)) { deathOpacity = 0 }
            try? await Task.sleep(for: .milliseconds(800))
            guard Task.isCancelled == false else { return }
            deathShown = false
        }
    }

    private func playAwards() {
        guard awardPlaying == false, awardQueue.isEmpty == false else { return }
        awardPlaying = true
        awardGeneration += 1
        let generation = awardGeneration
        awardTask = Task { @MainActor in
            while Task.isCancelled == false, generation == awardGeneration, awardQueue.isEmpty == false {
                awardText = awardQueue.removeFirst()
                awardShown = true
                withAnimation(.none) { awardOpacity = 1 }
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled || generation != awardGeneration { return }
                withAnimation(.easeOut(duration: 0.8)) { awardOpacity = 0 }
                try? await Task.sleep(for: .milliseconds(800))
                if Task.isCancelled || generation != awardGeneration { return }
            }
            guard generation == awardGeneration else { return }
            awardPlaying = false
            awardShown = false
            awardOpacity = 0
        }
    }
}
