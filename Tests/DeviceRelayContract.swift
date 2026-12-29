import Foundation

@MainActor private final class TestSocket: RelaySocket {
    typealias Packet = URLSessionWebSocketTask.Message
    var starts = 0
    var closed = false
    var sent: [Packet] = []
    private var received: [Packet] = []
    private var waiter: CheckedContinuation<Packet, Error>?

    func start() { starts += 1 }
    func send(_ message: Packet) async throws {
        guard !closed else { throw LinkError.offline }
        sent.append(message)
    }
    func receive() async throws -> Packet {
        guard !closed else { throw LinkError.offline }
        if !received.isEmpty { return received.removeFirst() }
        precondition(waiter == nil)
        return try await withCheckedThrowingContinuation { waiter = $0 }
    }
    func feed(_ message: Packet) {
        if let pending = waiter {
            waiter = nil
            pending.resume(returning: message)
        } else { received.append(message) }
    }
    func close() {
        closed = true
        waiter?.resume(throwing: LinkError.offline)
        waiter = nil
    }
}

@MainActor private final class TestPeer: RelayPeer {
    let id = UUID()
    var peer: Data { withUnsafeBytes(of: id.uuid) { Data($0) } }
    let relay: DeviceRelay
    var ready = false
    var stopped = false
    var messages: [Data] = []

    init(_ relay: DeviceRelay) { self.relay = relay }
    func relayReady() { ready = true }
    func receive(_ packet: Data) throws { messages.append(packet) }
    func stop(reason: LinkError) {
        stopped = true
        relay.detach(self)
    }
}

@MainActor enum DeviceRelayContract {
    private static func eventually(_ condition: () -> Bool) async {
        let end = ContinuousClock.now + .seconds(3)
        while !condition() {
            precondition(ContinuousClock.now < end, "Synthetic relay stalled")
            await Task.yield()
        }
    }

    static func run(_ device: DeviceSession) async throws {
        let socket = TestSocket()
        let relay = try DeviceRelay.shared(for: device) { _ in socket }
        let one = TestPeer(relay)
        try relay.attach(one)
        let shared = try DeviceRelay.shared(for: device) { _ in fatalError("Unexpected second socket") }
        let two = TestPeer(shared)
        try shared.attach(two)
        precondition(relay === shared && socket.starts == 1 && !one.ready && !two.ready)
        do {
            try shared.attach(one)
            fatalError("Duplicate workstation attached")
        } catch LinkError.rejected {}
        socket.feed(.string(#"{"ok":true}"#))
        await eventually { one.ready && two.ready }
        guard case .string(let registration) = socket.sent.first,
              let hello = try JSONSerialization.jsonObject(with: Data(registration.utf8)) as? Fields else {
            fatalError("Missing L1 registration")
        }
        precondition(hello.string("device_id") == device.tokens.device_id && hello.string("kind") == "phone")
        try relay.send([Data([1])], from: one)
        try shared.send([Data([2])], from: two)
        await eventually { socket.sent.count == 3 }
        guard case .data(let a) = socket.sent[1], case .data(let b) = socket.sent[2] else {
            fatalError("Wrong frame type")
        }
        precondition(a == one.peer + Data([1]) && b == two.peer + Data([2]))
        socket.feed(.data(two.peer + Data([9])))
        socket.feed(.data(one.peer + Data([8])))
        await eventually { one.messages.count == 1 }
        precondition(one.messages == [Data([8])] && two.messages == [Data([9])])
        socket.feed(.string("{\"error\":\"peer_offline\",\"to_device_id\":\"\(one.id.uuidString)\"}"))
        await eventually { one.stopped }
        precondition(!socket.closed && !two.stopped)
        let three = TestPeer(shared)
        try shared.attach(three)
        precondition(three.ready && socket.starts == 1)
        shared.detach(three)
        socket.feed(.data(three.peer + Data([7])))
        socket.feed(.data(two.peer + Data([6])))
        await eventually { two.messages.count == 2 }
        precondition(three.messages.isEmpty && !socket.closed)
        DeviceRelay.disconnect(device)
        precondition(socket.closed && two.stopped)

        let reopened = TestSocket()
        let current = try DeviceRelay.shared(for: device) { _ in reopened }
        let newPeer = TestPeer(current)
        try current.attach(newPeer)
        reopened.feed(.string(#"{"ok":true}"#))
        await eventually { newPeer.ready }
        current.detach(newPeer)
        precondition(current !== relay && reopened.closed)
    }
}
