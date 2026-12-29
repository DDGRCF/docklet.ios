import Foundation

/// 一次工作站连接独占一个 Noise 通道。断线后不把请求重放到新通道。
@MainActor
final class BridgeLink: ChatChannel, RelayPeer {
    private let relay: DeviceRelay
    private let tunnel: Tunnel
    let peer: Data
    private var sequence = 0
    private var handshake: CheckedContinuation<Void, Error>?
    private var pending: [Int: CheckedContinuation<String, Error>] = [:]
    private var deadlines: [Int: Task<Void, Never>] = [:]
    private var subscriptions = Set<String>()
    private var closed = false
    var listeners: [String: (Fields) -> Void] = [:]
    var disconnected: (() -> Void)?

    init(device: DeviceSession, id: String, pin: Data, psk: Data?) throws {
        guard let uuid = UUID(uuidString: id) else { throw LinkError.invalid }
        peer = withUnsafeBytes(of: uuid.uuid) { Data($0) }
        tunnel = try Tunnel(secret: device.privateKey, pinned: pin, psk: psk)
        relay = try DeviceRelay.shared(for: device)
    }

    func start() async throws -> Fields {
        let watchdog = Task { [weak self] in
            try? await Task.sleep(for: .seconds(15))
            if !Task.isCancelled { self?.stop(reason: .handshake) }
        }
        defer { watchdog.cancel() }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                guard !closed, handshake == nil, sequence == 0 else {
                    continuation.resume(throwing: LinkError.offline)
                    return
                }
                handshake = continuation
                do { try relay.attach(self) }
                catch {
                    handshake = nil
                    continuation.resume(throwing: error)
                }
            }
            let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "dev"
            let hello = try await call("hello", ["agent": "docklet-ios/" + version,
                "capabilities": WorkstationProtocol.required + ["terminal", "history", "native_pty_v1", "desktop_sessions_v1"]], "hello")
            try WorkstationProtocol.validate(hello)
            return hello
        } onCancel: { [weak self] in
            Task { @MainActor in self?.stop() }
        }
    }

    func relayReady() {
        do { try relay.send([tunnel.begin()], from: self) }
        catch { stop(reason: .handshake) }
    }

    private static func fields(_ json: String) throws -> Fields {
        guard let value = try JSONSerialization.jsonObject(with: Data(json.utf8)) as? Fields else { throw LinkError.invalid }
        return value
    }

    private func send(_ kind: String, _ body: Fields) throws -> Int {
        sequence += 1
        let raw = try JSONSerialization.data(withJSONObject: ["id": String(sequence), "version": 3, kind: body])
        let frames = try tunnel.seal(json: String(decoding: raw, as: UTF8.self))
        try relay.send(frames, from: self)
        return sequence
    }

    func call(_ kind: String, _ body: Fields = [:], _ response: String = "ack") async throws -> Fields {
        try Task.checkCancellation()
        guard !closed else { throw LinkError.offline }
        guard pending.count < 32 else { throw LinkError.limit }
        let id: Int
        do { id = try send(kind, body) }
        catch { stop(); throw error }
        let sid = body.string("session_id")
        if kind == "subscribe", !sid.isEmpty { subscriptions.insert(sid) }
        if kind == "unsubscribe" { subscriptions.remove(sid) }
        let restoring = kind == "start_session" && !body.string("resume_conversation_id").isEmpty
        let reply: String = try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            deadlines[id] = Task { [weak self] in
                try? await Task.sleep(for: .seconds(restoring ? 120 : 60))
                if !Task.isCancelled { self?.stop(reason: .timeout) }
            }
        }
        let value = try Self.fields(reply)
        if let error = value["error"] as? Fields {
            if kind == "agent_group" { throw GroupRequestError(code: error.number("code")) }
            if kind == "start_session", body["attach_existing"] != nil, error.number("code") == 2 {
                throw AttachError.notFound
            }
            throw LinkError.rejected(error.string("message"))
        }
        guard let result = value[response] as? Fields else { throw LinkError.invalid }
        return result
    }

    func receive(_ packet: Data) throws {
        if let handshake {
            // 同一设备重新打开工作站时，忽略上一条通道已在路上的加密事件。
            if packet.first == 0x03 { return }
            if let last = try tunnel.finish(packet: packet) { try relay.send([last], from: self) }
            self.handshake = nil
            handshake.resume()
            return
        }
        guard let json = try tunnel.open(packet: packet) else { return }
        switch try WorkstationProtocol.incoming(Self.fields(json)) {
        case .response(let reply):
            deadlines.removeValue(forKey: reply)?.cancel()
            pending.removeValue(forKey: reply)?.resume(returning: json)
        case .event(let update):
            dispatch(update)
        }
    }

    func stop(reason: LinkError = .offline) {
        guard !closed else { return }
        closed = true
        // 其他工作站仍可能复用中继，关窗时主动释放该工作站的流。
        for sid in subscriptions { _ = try? send("unsubscribe", ["session_id": sid]) }
        subscriptions.removeAll()
        listeners.removeAll()
        relay.detach(self)
        handshake?.resume(throwing: reason)
        handshake = nil
        for timer in deadlines.values { timer.cancel() }
        for item in pending.values { item.resume(throwing: reason) }
        pending.removeAll()
        deadlines.removeAll()
        disconnected?()
    }
}
