import Foundation

/// 同一台设备仅允许一次 L1 登记。独立的工作站窗口各自处理握手和加密帧。
@MainActor protocol RelayPeer: AnyObject {
    var peer: Data { get }
    func relayReady()
    func receive(_ packet: Data) throws
    func stop(reason: LinkError)
}

@MainActor protocol RelaySocket: AnyObject {
    func start()
    func send(_ message: URLSessionWebSocketTask.Message) async throws
    func receive() async throws -> URLSessionWebSocketTask.Message
    func close()
}

@MainActor private final class DeviceSocket: RelaySocket {
    private let connection: URLSession
    private let socket: URLSessionWebSocketTask

    init(device: DeviceSession) throws {
        guard var parts = URLComponents(url: device.origin, resolvingAgainstBaseURL: false),
              parts.scheme == "https" else { throw LinkError.invalid }
        parts.scheme = "wss"
        parts.path = "/ws/device"
        guard let url = parts.url else { throw LinkError.invalid }
        var request = URLRequest(url: url, timeoutInterval: 30)
        request.setValue("Bearer " + device.tokens.access_token, forHTTPHeaderField: "Authorization")
        request.setValue("3", forHTTPHeaderField: "X-OMS-Protocol")
        connection = URLSession(configuration: .ephemeral, delegate: RejectRedirects(), delegateQueue: nil)
        socket = connection.webSocketTask(with: request)
        socket.maximumMessageSize = 1024 * 1024
    }

    func start() { socket.resume() }
    func send(_ message: URLSessionWebSocketTask.Message) async throws { try await socket.send(message) }
    func receive() async throws -> URLSessionWebSocketTask.Message { try await socket.receive() }
    func close() {
        socket.cancel(with: .goingAway, reason: nil)
        connection.invalidateAndCancel()
    }
}

@MainActor final class DeviceRelay {
    private struct Identity: Hashable {
        let origin: URL
        let phone: String
    }
    private struct Target {
        weak var channel: (any RelayPeer)?
    }

    private static var connections: [Identity: DeviceRelay] = [:]
    private let identity: Identity
    private let socket: any RelaySocket
    private var channels: [Data: Target] = [:]
    private var registered = false
    private var closed = false
    private var queue: [URLSessionWebSocketTask.Message] = []
    private var reader: Task<Void, Never>?
    private var heartbeat: Task<Void, Never>?
    private var writer: Task<Void, Never>?

    static func shared(for device: DeviceSession, makeSocket: @MainActor (DeviceSession) throws -> any RelaySocket = {
        try DeviceSocket(device: $0)
    }) throws -> DeviceRelay {
        guard let phone = device.tokens.device_id, UUID(uuidString: phone) != nil else { throw LinkError.invalid }
        let key = Identity(origin: device.origin, phone: phone)
        if let current = connections[key] { return current }
        let relay = DeviceRelay(identity: key, socket: try makeSocket(device))
        connections[key] = relay
        return relay
    }

    static func disconnect(_ device: DeviceSession) {
        guard let phone = device.tokens.device_id else { return }
        connections[Identity(origin: device.origin, phone: phone)]?.shutdown()
    }

    private init(identity: Identity, socket: any RelaySocket) {
        self.identity = identity
        self.socket = socket
    }

    func attach(_ channel: any RelayPeer) throws {
        guard !closed, channel.peer.count == 16 else { throw LinkError.offline }
        guard channels[channel.peer]?.channel == nil else {
            throw LinkError.rejected(NSLocalizedString("这台工作站已在另一个窗口中打开。", comment: ""))
        }
        channels[channel.peer] = Target(channel: channel)
        if registered {
            channel.relayReady()
        } else if reader == nil {
            socket.start()
            reader = Task { await readLoop() }
        }
    }

    func detach(_ channel: any RelayPeer) {
        guard channels[channel.peer]?.channel === channel else { return }
        channels.removeValue(forKey: channel.peer)
        prune()
    }

    private func prune() {
        channels = channels.filter { $0.value.channel != nil }
        if channels.isEmpty { shutdown() }
    }

    private func readLoop() async {
        do {
            let registration: Fields = ["device_id": identity.phone, "kind": "phone", "protocol_version": 1]
            let text = String(decoding: try JSONSerialization.data(withJSONObject: registration), as: UTF8.self)
            try await socket.send(.string(text))
            guard case .string(let confirmation) = try await socket.receive(),
                  try Self.fields(confirmation).flag("ok"), !closed else { throw LinkError.handshake }
            registered = true
            for channel in channels.values.compactMap(\.channel) { channel.relayReady() }
            if closed { return }
            heartbeat = Task {
                do {
                    while !Task.isCancelled {
                        try await Task.sleep(for: .seconds(20))
                        prune()
                        guard !closed else { return }
                        try enqueue([.string(#"{"ping":true}"#)])
                    }
                } catch { shutdown() }
            }
            while !Task.isCancelled {
                let packet = try await socket.receive()
                try route(packet)
            }
        } catch {
            shutdown(reason: registered ? .offline : .handshake)
        }
    }

    private static func fields(_ text: String) throws -> Fields {
        guard let value = try JSONSerialization.jsonObject(with: Data(text.utf8)) as? Fields else { throw LinkError.invalid }
        return value
    }

    private func route(_ packet: URLSessionWebSocketTask.Message) throws {
        switch packet {
        case .string(let text):
            let control = try Self.fields(text)
            let unavailable = control.string("error") == "peer_offline"
            let offline = control.string("event") == "updated" && !control.flag("online")
            if unavailable || offline,
               let id = UUID(uuidString: control.string(unavailable ? "to_device_id" : "device_id")) {
                channels[withUnsafeBytes(of: id.uuid, { Data($0) })]?.channel?.stop(reason: .offline)
            }
        case .data(let data):
            guard data.count > 16, let target = channels[Data(data.prefix(16))]?.channel else { return }
            do { try target.receive(Data(data.dropFirst(16))) }
            catch { target.stop(reason: .invalid) }
        @unknown default: throw LinkError.invalid
        }
    }

    func send(_ packets: [Data], from channel: any RelayPeer) throws {
        guard registered, channels[channel.peer]?.channel === channel else { throw LinkError.offline }
        try enqueue(packets.map { .data(channel.peer + $0) })
    }

    /// 一个写入者维持各通道的加密顺序。每块最多约 60 KiB。
    private func enqueue(_ messages: [URLSessionWebSocketTask.Message]) throws {
        guard !closed else { throw LinkError.offline }
        guard queue.count + messages.count <= 400 else { throw LinkError.limit }
        queue.append(contentsOf: messages)
        if writer == nil {
            writer = Task {
                defer { writer = nil }
                do {
                    while !queue.isEmpty { try await socket.send(queue.removeFirst()) }
                } catch { shutdown() }
            }
        }
    }

    private func shutdown(reason: LinkError = .offline) {
        guard !closed else { return }
        closed = true
        if Self.connections[identity] === self { Self.connections.removeValue(forKey: identity) }
        reader?.cancel()
        writer?.cancel()
        heartbeat?.cancel()
        socket.close()
        let active = channels.values.compactMap(\.channel)
        channels.removeAll()
        queue.removeAll()
        for channel in active { channel.stop(reason: reason) }
    }
}
