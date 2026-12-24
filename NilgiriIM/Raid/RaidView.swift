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
    @StateObject private var raid: RaidSession
    @State private var showLiveSheet = false

    init(playerName: String) {
        _raid = StateObject(wrappedValue: RaidSession(playerName: playerName))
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

                HStack {
                    RaidDPad { dx, dz in
                        raid.setMove(dx: dx, dz: dz)
                    }
                    .padding(.leading, 16)
                    .padding(.bottom, 78)
                    Spacer()
                    RaidHotButtons(page: $raid.hotPage) { name in
                        raid.hotButton(name)
                    }
                    .padding(.trailing, 12)
                    .padding(.bottom, 78)
                }
                .frame(maxHeight: .infinity, alignment: .bottom)
            }
        }
        .background(Color.black)
        .statusBarHidden(true)
        .persistentSystemOverlays(.hidden)
        .onAppear {
            RaidOrientation.lockLandscape()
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
                Text(hpLine(player))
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

/// Lower-left analog pad. Reports a continuous `dx, dz` vector while held.
private struct RaidDPad: View {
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
                    // Screen up is −z wait: map +z is "up" the 500 ft width.
                    // Screen right is +x. Screen up is −view Y, which we map to +z
                    // so walking "north" on the pad increases z.
                    onChange(Double(dx / radius), Double(-dy / radius))
                }
                .onEnded { _ in
                    knob = .zero
                    onChange(0, 0)
                }
        )
        .accessibilityLabel("Move")
    }
}

/// Right-rail hot buttons. Horizontal swipe pages extra slots.
private struct RaidHotButtons: View {
    @Binding var page: Int
    var onPress: (String) -> Void

    private let pages: [[String]] = [
        ["Attack", "Kick", "Heal", "Bless"],
        ["Fireball", "Loot/Use", "Leave"]
    ]

    var body: some View {
        VStack(spacing: 8) {
            ForEach(pages[safe: page] ?? pages[0], id: \.self) { name in
                Button(name) {
                    onPress(name)
                }
                .font(.caption.weight(.semibold))
                .frame(width: 86, height: 34)
                .background(Color.white.opacity(0.16))
                .foregroundStyle(.white)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            }
            HStack(spacing: 6) {
                ForEach(0..<pages.count, id: \.self) { index in
                    Circle()
                        .fill(index == page ? Color.white : Color.white.opacity(0.3))
                        .frame(width: 6, height: 6)
                }
            }
        }
        .gesture(
            DragGesture(minimumDistance: 24)
                .onEnded { value in
                    if value.translation.width < -24 {
                        page = min(page + 1, pages.count - 1)
                    } else if value.translation.width > 24 {
                        page = max(page - 1, 0)
                    }
                }
        )
        .accessibilityHint("Swipe sideways for more actions.")
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
