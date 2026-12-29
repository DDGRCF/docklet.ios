import Foundation

enum WorkstationProtocol {
    static let required = ["chat_identity_v2", "input_delivery_v1", "native_access_v1", "agent_group_v2", "agent_reference_v1"]

    static func validate(_ hello: Fields) throws {
        guard let capabilities = hello["capabilities"] as? [String],
              Set(required).isSubset(of: capabilities) else { throw LinkError.handshake }
    }

    enum Incoming {
        case response(Int)
        case event(Fields)
    }

    static func incoming(_ frame: Fields) throws -> Incoming {
        guard frame.number("version") == 3 else { throw LinkError.invalid }
        let id = frame.number("id"), reply = frame.number("reply_to")
        if let event = frame["event"] as? Fields {
            guard id == 0, reply == 0, !event.string("session_id").isEmpty,
                  event.number("event_seq") > 0 else { throw LinkError.invalid }
            return .event(event)
        }
        guard id > 0, reply > 0 else { throw LinkError.invalid }
        return .response(reply)
    }
}

struct GroupRequestError: Error {
    let code: Int
}

enum AttachError: Error { case notFound }

enum LinkError: LocalizedError {
    case offline, handshake, invalid, timeout, rejected(String), limit
    var errorDescription: String? {
        switch self {
        case .offline: NSLocalizedString("工作站已断开，请重新连接。", comment: "")
        case .handshake: NSLocalizedString("无法验证工作站，请核对公钥指纹和工作站版本。", comment: "")
        case .invalid: NSLocalizedString("工作站响应无效，请刷新。", comment: "")
        case .timeout: NSLocalizedString("请求超时，操作可能已执行，请先核对记录。", comment: "")
        case .rejected(let text): text.isEmpty ? NSLocalizedString("工作站拒绝了请求。", comment: "") : text
        case .limit: NSLocalizedString("超出传输限制。", comment: "")
        }
    }
}

@MainActor protocol ChatChannel: AnyObject {
    var listeners: [String: (Fields) -> Void] { get set }
    func call(_ kind: String, _ body: Fields, _ response: String) async throws -> Fields
}

extension ChatChannel {
    func listen(_ session: String, handler: ((Fields) -> Void)?) { listeners[session] = handler }

    func dispatch(_ update: Fields) { listeners[update.string("session_id")]?(update) }

    func call(_ kind: String, _ body: Fields) async throws -> Fields {
        try await call(kind, body, "ack")
    }
}
