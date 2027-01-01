import Foundation

/// Client ↔ Raid Service hop: `URLSessionWebSocketTask`, one JSON object per text frame.
final class RaidWebSocketClient: NSObject, URLSessionWebSocketDelegate {
    var onInbound: ((RaidInbound) -> Void)?
    var onStatus: ((String) -> Void)?
    var onClosed: ((String) -> Void)?

    private var session: URLSession?
    private var task: URLSessionWebSocketTask?
    private var pingTimer: Timer?
    private var authenticated = false
    private var closed = false
    private let queue = DispatchQueue(label: "net.nilgiri.raid.websocket")

    func connect(url: URL, token: String, raidId: String? = nil, playerName: String? = nil) {
        disconnect(reason: nil)
        closed = false
        authenticated = false
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = false
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        self.session = session
        let task = session.webSocketTask(with: url)
        self.task = task
        onStatus?("Connecting to \(url.absoluteString)…")
        task.resume()
        sendAuth(token: token, raidId: raidId, playerName: playerName)
        receiveNext()
        startPing()
    }

    func disconnect(reason: String?) {
        closed = true
        pingTimer?.invalidate()
        pingTimer = nil
        task?.cancel(with: .goingAway, reason: nil)
        task = nil
        session?.invalidateAndCancel()
        session = nil
        authenticated = false
        if let reason {
            onClosed?(reason)
        }
    }

    func sendMove(dx: Double, dz: Double, facing: Double?, x: Double? = nil, z: Double? = nil) {
        send(RaidMoveMessage(dx: dx, dz: dz, facing: facing, x: x, z: z))
    }

    func sendTarget(_ entityId: String) {
        send(RaidTargetMessage(entityId: entityId))
    }

    func sendAction(
        kind: String,
        targetId: String? = nil,
        spell: String? = nil,
        aoe: Bool? = nil,
        verb: String? = nil,
        text: String? = nil
    ) {
        send(RaidActionMessage(kind: kind, targetId: targetId, spell: spell, aoe: aoe, verb: verb, text: text))
    }

    func sendPing() {
        let millis = Date().timeIntervalSince1970 * 1000
        send(RaidPingMessage(t: millis))
    }

    /// First frame is `auth` with the one-time join token. `raid_id` and
    /// player name ride along so a handoff join carries the same identity
    /// the MUD issued; the current Raid Service reads `token`.
    private func sendAuth(token: String, raidId: String?, playerName: String?) {
        send(
            RaidAuthMessage(token: token, raidId: raidId, playerName: playerName),
            allowBeforeAuth: true
        )
    }

    private func send<T: Encodable>(_ message: T, allowBeforeAuth: Bool = false) {
        guard let task else { return }
        if allowBeforeAuth == false, authenticated == false { return }
        do {
            let text = try RaidWire.encode(message)
            task.send(.string(text)) { [weak self] error in
                if let error {
                    self?.fail("Send failed: \(error.localizedDescription)")
                }
            }
        } catch {
            onStatus?("Could not encode raid frame.")
        }
    }

    private func receiveNext() {
        task?.receive { [weak self] result in
            guard let self, self.closed == false else { return }
            switch result {
            case .failure(let error):
                self.fail(error.localizedDescription)
            case .success(let message):
                switch message {
                case .string(let text):
                    self.handle(text: text)
                case .data(let data):
                    if let text = String(data: data, encoding: .utf8) {
                        self.handle(text: text)
                    } else {
                        self.onStatus?("Ignored a binary raid frame.")
                    }
                @unknown default:
                    break
                }
                self.receiveNext()
            }
        }
    }

    private func handle(text: String) {
        do {
            let inbound = try RaidWire.decodeInbound(text)
            if case .raidInit = inbound {
                authenticated = true
            }
            DispatchQueue.main.async {
                self.onInbound?(inbound)
            }
        } catch RaidProtocolError.unknownType(let type) {
            DispatchQueue.main.async {
                self.onStatus?("Unknown raid frame \(type).")
            }
        } catch {
            DispatchQueue.main.async {
                self.onStatus?("Malformed raid frame.")
            }
        }
    }

    private func startPing() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pingTimer?.invalidate()
            self.pingTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
                self?.sendPing()
            }
        }
    }

    private func fail(_ message: String) {
        guard closed == false else { return }
        closed = true
        pingTimer?.invalidate()
        pingTimer = nil
        DispatchQueue.main.async {
            self.onClosed?(message)
        }
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        DispatchQueue.main.async {
            self.onStatus?("Raid socket open. Authenticating…")
        }
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        fail("Raid socket closed.")
    }
}
