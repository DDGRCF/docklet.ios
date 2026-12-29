import Foundation
import CryptoKit

/// 持久化的通知索引仅含随机标识、时间和分层摘要，不保留路径、请求正文或明文设备信息。
struct AlertDestination: Codable, Identifiable, Equatable {
    let id: String
    let created: Date
    let station: Data
    private let session: Data
    private let request: Data?
    var needsRequest: Bool { request != nil }

    private static func digest(_ base: Data, _ fields: [String]) -> Data {
        var bytes = base
        for field in fields {
            let part = Data(field.utf8)
            withUnsafeBytes(of: UInt64(part.count).bigEndian) { bytes.append(contentsOf: $0) }
            bytes.append(part)
        }
        return Data(SHA256.hash(data: bytes))
    }

    static func stationKey(device: DeviceSession, stationID: String) -> Data {
        digest(Data(), [device.origin.absoluteString, device.tokens.user_id ?? "", device.tokens.device_id ?? "", stationID])
    }

    init(id: String, station: Data, entry: RemoteEntry, conversation: String, request: Fields? = nil, now: Date = Date()) {
        self.id = id
        self.station = station
        created = now
        let target = Self.digest(station, [entry.tool, entry.sessionID, entry.instance, conversation])
        session = target
        self.request = request.map { Self.digest(target, [$0.string("request_id"), String($0.number("kind"))]) }
    }

    func valid(at now: Date) -> Bool {
        let age = now.timeIntervalSince(created)
        return age >= 0 && age < 24 * 60 * 60
    }

    func matches(_ entry: RemoteEntry, conversation: String) -> Bool {
        guard !entry.sessionID.isEmpty, !entry.terminal, !conversation.isEmpty, !conversation.hasPrefix("_pending_") else { return false }
        return session == Self.digest(station, [entry.tool, entry.sessionID, entry.instance, conversation])
    }

    func matches(_ pending: Fields) -> Bool {
        let id = pending.string("request_id")
        guard let request, !id.isEmpty, !pending.flag("resolved") else { return false }
        return request == Self.digest(session, [id, String(pending.number("kind"))])
    }
}
