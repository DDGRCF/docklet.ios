import Foundation
import CryptoKit

struct LoginAttempt {
    static let callbackScheme = "docklet"
    let nonce = UUID().uuidString

    func start(at origin: URL) throws -> URL {
        var parts = URLComponents(url: origin.appending(path: "auth/github/start"), resolvingAgainstBaseURL: false)
        parts?.queryItems = [URLQueryItem(name: "redirect_uri", value: Self.callbackScheme + "://auth/callback?nonce=" + nonce)]
        guard let url = parts?.url else { throw RelayFailure.origin }
        return url
    }

    func code(from url: URL) throws -> String {
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == Self.callbackScheme, parts.host == "auth", parts.path == "/callback",
              parts.port == nil, parts.user == nil, parts.password == nil, parts.fragment == nil,
              let items = parts.queryItems, items.count == 2,
              items.first(where: { $0.name == "nonce" })?.value == nonce,
              let code = items.first(where: { $0.name == "code" })?.value, !code.isEmpty
        else { throw RelayFailure.callback }
        return code
    }
}

final class RejectRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct RelayClient: Sendable {
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, Int)
    let origin: URL
    private let send: Transport

    init(_ address: String, transport: Transport? = nil) throws {
        let text = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: text, encodingInvalidCharacters: false),
              parts.scheme?.lowercased() == "https", let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/", (1...65535).contains(parts.port ?? 443)
        else { throw RelayFailure.origin }
        parts.scheme = "https"
        parts.host = host.lowercased()
        if parts.port == 443 { parts.port = nil }
        parts.path = ""
        guard let origin = parts.url else { throw RelayFailure.origin }
        self.origin = origin
        self.send = transport ?? { request in
            let (data, response) = try await URLSession.shared.data(for: request, delegate: RejectRedirects())
            guard let http = response as? HTTPURLResponse else { throw RelayFailure.invalidData }
            return (data, http.statusCode)
        }
    }

    private func request(_ path: String, _ fields: [String: String]? = nil,
                         bearer: String? = nil) async throws -> (Data, Int) {
        var request = URLRequest(url: origin.appending(path: path), cachePolicy: .reloadIgnoringLocalCacheData,
                                 timeoutInterval: 20)
        request.httpShouldHandleCookies = false
        request.setValue("no-store", forHTTPHeaderField: "Cache-Control")
        if let bearer { request.setValue("Bearer " + bearer, forHTTPHeaderField: "Authorization") }
        if let fields {
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONEncoder().encode(fields)
        }
        let (data, status) = try await send(request)
        if status == 401 || status == 403 {
            struct Failure: Decodable {
                struct Reason: Decodable { let code: String }
                let error: Reason
            }
            let code = try? JSONDecoder().decode(Failure.self, from: data).error.code
            if code == "invalid_totp" { throw RelayFailure.invalidCode }
            throw RelayFailure.expired
        }
        guard status == 200 || (status == 202 && path == "auth/token/exchange")
        else { throw RelayFailure.unavailable(status) }
        return (data, status)
    }

    private func decode<T: Decodable>(_ type: T.Type, _ data: Data) throws -> T {
        guard let value = try? JSONDecoder().decode(type, from: data) else { throw RelayFailure.invalidData }
        return value
    }

    private func tokens(_ data: Data) throws -> RelayTokens {
        let result = try decode(RelayTokens.self, data)
        guard result.valid else { throw RelayFailure.invalidData }
        return result
    }

    func exchange(_ code: String) async throws -> LoginReply {
        let (data, status) = try await request("auth/token/exchange", ["code": code])
        if status == 202 {
            struct Challenge: Decodable { let mfa_ticket: String; let totp_enrolled: Bool }
            let value = try decode(Challenge.self, data)
            guard !value.mfa_ticket.isEmpty else { throw RelayFailure.invalidData }
            return .challenge(ticket: value.mfa_ticket, enrolled: value.totp_enrolled)
        }
        return .authenticated(try tokens(data))
    }

    func enroll(ticket: String) async throws -> String {
        struct Enrollment: Decodable { let secret: String }
        let (data, _) = try await request("auth/totp/enroll", ["mfa_ticket": ticket])
        let secret = try decode(Enrollment.self, data).secret
        guard !secret.isEmpty else { throw RelayFailure.invalidData }
        return secret
    }

    func verify(ticket: String, code: String, enrolling: Bool) async throws -> (RelayTokens, [String]) {
        let (data, _) = try await request(enrolling ? "auth/totp/confirm" : "auth/totp/verify",
                                          ["mfa_ticket": ticket, "code": code])
        struct Recovery: Decodable { let recovery_codes: [String] }
        let recovery = enrolling ? try decode(Recovery.self, data).recovery_codes : []
        return (try tokens(data), recovery)
    }

    func register(_ login: RelayTokens, name: String) async throws -> DeviceSession {
        let key = Curve25519.KeyAgreement.PrivateKey()
        let fields = ["kind": "phone", "name": name, "pubkey": key.publicKey.rawRepresentation.base64EncodedString()]
        let (data, _) = try await request("devices/pair", fields, bearer: login.access_token)
        let bound = try tokens(data)
        // 登记响应中的 user_id 位于 device 内，首次保存和轮换后须使用同一账号的数据目录。
        struct Registration: Decodable {
            struct Device: Decodable { let id, user_id, kind, pubkey: String }
            let device: Device
        }
        let registered = try decode(Registration.self, data).device
        guard registered.id == bound.device_id, UUID(uuidString: registered.id) != nil,
              !registered.user_id.isEmpty, registered.user_id == login.user_id,
              registered.kind == "phone", registered.pubkey == fields["pubkey"] else { throw RelayFailure.invalidData }
        let credentials = RelayTokens(access_token: bound.access_token, refresh_token: bound.refresh_token,
                                      expires_at_ms: bound.expires_at_ms, device_id: registered.id, user_id: registered.user_id)
        return DeviceSession(origin: origin, privateKey: key.rawRepresentation, tokens: credentials)
    }

    func refresh(_ session: DeviceSession) async throws -> DeviceSession {
        guard session.origin == origin else { throw RelayFailure.origin }
        let (data, _) = try await request("auth/token/refresh", ["refresh_token": session.tokens.refresh_token])
        var updated = session
        updated.tokens = try tokens(data)
        guard updated.tokens.device_id == session.tokens.device_id, updated.tokens.user_id == session.tokens.user_id else { throw RelayFailure.invalidData }
        return updated
    }

    private struct ListedDevice: Decodable {
        let station: Station
        let pubkey: String

        private enum CodingKeys: CodingKey { case pubkey }
        init(from decoder: Decoder) throws {
            station = try Station(from: decoder)
            pubkey = try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .pubkey)
        }
    }

    private func bridges(_ session: DeviceSession) async throws -> [ListedDevice] {
        guard session.origin == origin else { throw RelayFailure.origin }
        struct Devices: Decodable { let devices: [ListedDevice] }
        let (data, _) = try await request("devices", bearer: session.tokens.access_token)
        return try decode(Devices.self, data).devices.filter { $0.station.kind == "bridge" && $0.station.revoked_at == nil }
    }

    func stations(_ session: DeviceSession) async throws -> [Station] {
        try await bridges(session).map(\.station)
            .sorted { $0.online != $1.online ? $0.online : $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    func logout(_ tokens: RelayTokens) async throws {
        _ = try await request("auth/logout", ["refresh_token": tokens.refresh_token])
    }
}

struct Enrollment: Sendable {
    enum Action: String, Decodable, Sendable { case login, pair }

    let origin: URL
    let action: Action
    let name: String
    let id: String
    let key: Data
    let secret: Data

    var checkCode: String { String(id.prefix(8)) }
    var fingerprint: String { SHA256.hash(data: key).prefix(6).map { String(format: "%02x", $0) }.joined() }

    init(payload: String, origin: URL) throws {
        struct QR: Decodable {
            let v: Int
            let action: Action
            let name, relay, eid: String
            let pk, psk: Data
        }
        guard payload.utf8.count <= 2048,
              let qr = try? JSONDecoder().decode(QR.self, from: Data(payload.utf8)),
              qr.v == 2, qr.pk.count == 32, qr.psk.count == 32,
              !qr.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, qr.name.utf16.count <= 128,
              qr.name.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) &&
                  $0.properties.generalCategory != .format }) else { throw RelayFailure.invalidData }
        switch qr.action {
        case .login:
            guard qr.eid.wholeMatch(of: #/[A-HJ-NP-Z2-9]{8}/#) != nil else { throw RelayFailure.invalidData }
        case .pair:
            guard UUID(uuidString: qr.eid)?.uuidString.lowercased() == qr.eid else { throw RelayFailure.invalidData }
        }
        guard try RelayClient(qr.relay).origin == origin else { throw RelayFailure.origin }
        self.origin = origin
        action = qr.action
        name = qr.name
        id = qr.eid
        key = qr.pk
        secret = qr.psk
    }
}

enum PairingFailure: LocalizedError {
    case timeout, obsolete

    var errorDescription: String? {
        switch self {
        case .timeout: NSLocalizedString("工作站未在一分钟内上线，请检查电脑连接并重新扫码。", comment: "")
        case .obsolete: NSLocalizedString("二维码已失效，请在电脑上重新运行 docklet setup。", comment: "")
        }
    }
}

extension RelayClient {
    func approve(_ enrollment: Enrollment, device: DeviceSession) async throws -> Station {
        guard origin == device.origin, origin == enrollment.origin, let phone = device.tokens.device_id,
              !phone.isEmpty else { throw RelayFailure.origin }
        let station: Station
        do {
            try Task.checkCancellation()
            switch enrollment.action {
            case .login:
                struct Approval: Decodable { let ok: Bool }
                let (data, _) = try await request("auth/device/approve", ["user_code": enrollment.id],
                                                  bearer: device.tokens.access_token)
                guard try decode(Approval.self, data).ok else { throw RelayFailure.invalidData }
                station = try await waitForBridge(device, key: enrollment.key)
            case .pair:
                struct Approval: Decodable {
                    let ok: Bool
                    let enroll_id, bridge_device_id, bridge_name: String
                    let bridge_pubkey: Data
                }
                let (data, _) = try await request("devices/enroll/approve",
                    ["enroll_id": enrollment.id, "device_id": phone], bearer: device.tokens.access_token)
                let reply = try decode(Approval.self, data)
                guard reply.ok, reply.enroll_id == enrollment.id, reply.bridge_pubkey == enrollment.key
                else { throw RelayFailure.invalidData }
                station = Station(id: reply.bridge_device_id, kind: "bridge", name: reply.bridge_name,
                                  online: true, revoked_at: nil)
            }
        } catch RelayFailure.unavailable(let status) where [404, 409, 410].contains(status) {
            throw PairingFailure.obsolete
        }
        try Task.checkCancellation()
        guard UUID(uuidString: station.id) != nil, device.pins[station.id].map({ $0 == enrollment.key }) ?? true
        else { throw RelayFailure.invalidData }
        return station
    }

    private func waitForBridge(_ device: DeviceSession, key: Data) async throws -> Station {
        try await withThrowingTaskGroup(of: Station.self) { group in
            group.addTask {
                try await Task.sleep(for: .seconds(60))
                throw PairingFailure.timeout
            }
            group.addTask {
                while true {
                    try Task.checkCancellation()
                    let matches = try await bridges(device).filter {
                        $0.station.online && Data(base64Encoded: $0.pubkey) == key
                    }
                    guard matches.count <= 1 else { throw RelayFailure.invalidData }
                    if let match = matches.first { return match.station }
                    try await Task.sleep(for: .milliseconds(1500))
                }
            }
            defer { group.cancelAll() }
            guard let station = try await group.next() else { throw CancellationError() }
            return station
        }
    }
}
