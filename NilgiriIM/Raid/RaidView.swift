import SwiftUI
import UIKit

/// Unobtrusive launch flag shared by login, the play screen, and RootView.
@MainActor
final class RaidLaunchStore: ObservableObject {
    @Published var presented = false

    func open() {
        presented = true
    }

    func close() {
        presented = false
        RaidOrientation.unlock()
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

    init(playerName: String) {
        _raid = StateObject(wrappedValue: RaidSession(playerName: playerName))
    }

    /// Raid equivalent of the transcript hilite: the targeted entity's label.
    private var raidTargetName: String? {
        guard let id = raid.world.targetedId, let entity = raid.world.entity(id: id) else {
            return nil
        }
        return entity.label
    }

    var body: some View {
        GeometryReader { geo in
            ZStack {
                RaidViewport(session: raid)
                    .ignoresSafeArea()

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
                    // Same trailing gap as the play screen, so the right-edge
                    // action-menu strip keeps its swipe.
                    Color.clear
                        .frame(width: 28, height: 1)
                        .allowsHitTesting(false)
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
                    }
                )
            }
            .accessibilityAction(named: Text("Action buttons")) {
                actionSlotsOpenRequest.toggle()
            }
        }
        .background(Color.black)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            RaidOrientation.lockLandscape()
            keyboardPrefs.reload()
            raid.onDismiss = {
                raidLaunch.close()
            }
        }
        .onDisappear {
            raid.shutdown()
            RaidOrientation.unlock()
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

            Button(raid.mode == .sandbox ? "Live" : "Sandbox") {
                if raid.mode == .sandbox {
                    showLiveSheet = true
                } else {
                    raid.startSandbox()
                }
            }
            .buttonStyle(RaidChromeButtonStyle())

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

            VStack(alignment: .leading, spacing: 2) {
                ForEach(Array(paddedLog.enumerated()), id: \.offset) { _, line in
                    Text(line)
                        .font(.caption.monospaced())
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(maxWidth: min(width * 0.62, 520), alignment: .leading)
            .background(Color.black.opacity(0.45))
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var paddedLog: [String] {
        var lines = raid.logLines
        while lines.count < 3 {
            lines.insert(" ", at: 0)
        }
        return Array(lines.suffix(3))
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
            .accessibilityHint("Tap to orbit the camera. Double tap to reset the camera behind the player.")
            .accessibilityAction {
                onSingleTap()
            }
    }
}

/// Lower-left analog pad. Reports a continuous pad vector while held.
private struct RaidDPad: View {
    var cameraOrbitActive: Bool
    var onChange: (Double, Double) -> Void
    @State private var knob = CGSize.zero
    private let size: CGFloat = 118
    private let knobSize: CGFloat = 46

    var body: some View {
        ZStack {
            Circle()
                .fill(Color.white.opacity(0.12))
            Circle()
                .stroke(Color.white.opacity(0.35), lineWidth: 1)
            Circle()
                .fill(Color.white.opacity(0.35))
                .frame(width: knobSize, height: knobSize)
                .offset(knob)
        }
        .frame(width: size, height: size)
        .contentShape(Circle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .onChanged { value in
                    let radius = (size - knobSize) / 2
                    var dx = value.location.x - size / 2
                    var dy = value.location.y - size / 2
                    let length = hypot(dx, dy)
                    if length > radius, length > 0 {
                        dx = dx / length * radius
                        dy = dy / length * radius
                    }
                    knob = CGSize(width: dx, height: dy)
                    // padX > 0 is Right on the pad; padY > 0 is Up. Session maps
                    // those axes to player steering or camera orbit.
                    onChange(Double(dx / radius), Double(-dy / radius))
                }
                .onEnded { _ in
                    knob = .zero
                    onChange(0, 0)
                }
        )
        .accessibilityLabel(cameraOrbitActive ? "Camera" : "Move")
    }
}

