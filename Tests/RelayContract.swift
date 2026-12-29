import CryptoKit
import Foundation

@main
struct RelayContract {
    static func main() async throws {
        let origin = "https://relay.example:8443"
        for invalid in ["http://relay.example", "https://x@relay.example", "https://relay.example?a", "https://relay.example/test"] {
            precondition((try? RelayClient(invalid)) == nil)
        }
        let login = LoginAttempt()
        let start = try login.start(at: RelayClient(origin).origin)
        let redirect = URLComponents(url: start, resolvingAgainstBaseURL: false)?.queryItems?.first?.value
        guard let redirect, let callback = URL(string: redirect + "&code=sample") else { fatalError("Missing callback") }
        let code = try login.code(from: callback)
        precondition(code == "sample" && callback.scheme == "docklet")
        precondition((try? login.code(from: URL(string: redirect.replacingOccurrences(of: "docklet://", with: "other://") + "&code=sample")!)) == nil)
        precondition((try? LoginAttempt().code(from: callback)) == nil)
        precondition((try? login.code(from: URL(string: callback.absoluteString + "&code=other")!)) == nil)

        let phone = "baaca83d-a821-4cf5-80ef-7917a0402170"
        let bridge = "27aba4ed-1123-4d26-9ec0-2e80c0f19f89"
        let eid = "7caa5f21-a7b1-4a4d-8788-2ca40cad1cc3"
        let pin = Data(repeating: 1, count: 32)
        let key = pin.base64EncodedString()
        let secret = Data(repeating: 2, count: 32).base64EncodedString()
        let client = try RelayClient(origin) { request in
            guard let url = request.url else { fatalError("Missing URL") }
            precondition(url.host == "relay.example" && url.port == 8443)
            let fields = try JSONDecoder().decode([String:String].self, from: request.httpBody ?? Data("{}".utf8))
            let bearer = request.value(forHTTPHeaderField: "Authorization")
            let response: String
            switch url.path {
            case "/auth/token/exchange":
                precondition(fields["code"] == "sample" && bearer == nil)
                return (Data(#"{"mfa_ticket":"ticket","totp_enrolled":true}"#.utf8), 202)
            case "/auth/totp/verify":
                precondition(fields["mfa_ticket"] == "ticket")
                if fields["code"] != "123456" {
                    return (Data(#"{"error":{"code":"invalid_totp"}}"#.utf8), 401)
                }
                response = #"{"access_token":"login","refresh_token":"initial","expires_at_ms":1,"user_id":"user","device_id":""}"#
            case "/devices/pair":
                precondition(bearer == "Bearer login" && fields["kind"] == "phone")
                guard let encoded = fields["pubkey"], Data(base64Encoded: encoded)?.count == 32 else {
                    fatalError("Missing device key")
                }
                response = """
                {"access_token":"bound","refresh_token":"old","expires_at_ms":2,"device_id":"\(phone)",
                 "device":{"id":"\(phone)","user_id":"user","pubkey":"\(encoded)","kind":"phone"}}
                """
            case "/auth/token/refresh":
                precondition(fields["refresh_token"] == "old" && bearer == nil)
                response = """
                {"access_token":"new","refresh_token":"rotated","expires_at_ms":3,"device_id":"\(phone)","user_id":"user"}
                """
            case "/devices/enroll/approve":
                precondition(bearer == "Bearer new" && fields == ["device_id": phone, "enroll_id": eid])
                response = """
                {"ok":true,"enroll_id":"\(eid)","bridge_device_id":"\(bridge)","bridge_name":"Desk","bridge_pubkey":"\(key)"}
                """
            case "/auth/device/approve":
                precondition(bearer == "Bearer new" && fields == ["user_code": "AX34NP79"])
                response = #"{"ok":true}"#
            case "/devices":
                precondition(bearer == "Bearer new" && request.httpMethod == "GET")
                response = """
                {"devices":[
                  {"id":"a","kind":"bridge","name":"Laptop","online":false,"pubkey":"\(key)"},
                  {"id":"b","kind":"phone","name":"Phone","online":true,"pubkey":"\(key)"},
                  {"id":"c","kind":"bridge","name":"Revoked","online":true,"revoked_at":99,"pubkey":"\(key)"},
                  {"id":"\(bridge)","kind":"bridge","name":"Desk","online":true,"pubkey":"\(key)"}
                ]}
                """
            case "/auth/logout":
                precondition(fields["refresh_token"] == "rotated")
                response = "{}"
            default: fatalError("Unexpected request")
            }
            return (Data(response.utf8), 200)
        }
        guard case let .challenge(ticket, true) = try await client.exchange(code) else { fatalError("Missing MFA") }
        do {
            _ = try await client.verify(ticket: ticket, code: "invalid", enrolling: false)
            fatalError("Invalid code accepted")
        } catch RelayFailure.invalidCode {}
        let (tokens, _) = try await client.verify(ticket: ticket, code: "123456", enrolling: false)
        let device = try await client.register(tokens, name: "iPhone")
        let credentials = try JSONEncoder().encode(device)
        let restored = try JSONDecoder().decode(DeviceSession.self, from: credentials)
        precondition(restored.pins.isEmpty)
        var incomplete = try JSONSerialization.jsonObject(with: credentials) as! [String: Any]
        incomplete.removeValue(forKey: "pins")
        let withoutPins = try JSONSerialization.data(withJSONObject: incomplete)
        precondition((try? JSONDecoder().decode(DeviceSession.self, from: withoutPins)) == nil)
        let refreshed = try await client.refresh(restored)
        precondition(device.tokens.user_id == "user" && refreshed.tokens.user_id == device.tokens.user_id)
        precondition(refreshed.privateKey == device.privateKey && refreshed.tokens.refresh_token == "rotated")
        try await DeviceRelayContract.run(refreshed)
        try verifyNotification(refreshed, bridge: bridge)
        let other = try RelayClient("https://other.example") { _ in fatalError("Credentials sent to another relay") }
        do {
            _ = try await other.stations(refreshed)
            fatalError("Origin mismatch accepted")
        } catch RelayFailure.origin {}
        let stations = try await client.stations(refreshed)
        precondition(stations.map(\.id) == [bridge, "a"])
        let qr = """
        {"v":2,"relay":"\(origin)","action":"pair","eid":"\(eid)","pk":"\(key)","psk":"\(secret)","name":"Desk"}
        """
        let firstQR = qr.replacingOccurrences(of: "pair", with: "login").replacingOccurrences(of: eid, with: "AX34NP79")
        let pairing = try Enrollment(payload: qr, origin: client.origin)
        let first = try Enrollment(payload: firstQR, origin: client.origin)
        precondition(pairing.checkCode == "7caa5f21" && first.checkCode == "AX34NP79")
        precondition(first.fingerprint == "72cd6e8422c4" && pairing.secret.base64EncodedString() == secret)
        precondition((try? Enrollment(payload: qr, origin: other.origin)) == nil)
        for invalid in [
            "000008", qr.replacingOccurrences(of: #""v":2"#, with: #""v":1"#),
            qr.replacingOccurrences(of: "pair", with: "transfer"),
            qr.replacingOccurrences(of: eid, with: "7caa5f21"),
            firstQR.replacingOccurrences(of: "AX34NP79", with: "AX34NP0I"),
            qr.replacingOccurrences(of: "Desk", with: "A\u{202e}B"),
            qr.replacingOccurrences(of: key, with: "AQI="),
            qr.replacingOccurrences(of: secret, with: "A"),
            qr + String(repeating: " ", count: 2048),
        ] {
            precondition((try? Enrollment(payload: invalid, origin: client.origin)) == nil)
        }
        for item in [pairing, first] {
            let station = try await client.approve(item, device: refreshed)
            precondition(station.id == bridge && station.name == "Desk")
            var changed = refreshed
            changed.pins = [station.id: Data(repeating: 3, count: 32)]
            do {
                _ = try await client.approve(item, device: changed)
                fatalError("Changed pin accepted")
            } catch RelayFailure.invalidData {}
        }
        let conflicting = try RelayClient(origin) { request in
            if request.url?.path == "/auth/device/approve" { return (Data(#"{"ok":true}"#.utf8), 200) }
            let reply = """
            {"devices":[
              {"id":"\(eid)","kind":"bridge","name":"Other","online":true,"pubkey":"\(key)"},
              {"id":"\(bridge)","kind":"bridge","name":"Desk","online":true,"pubkey":"\(key)"}
            ]}
            """
            return (Data(reply.utf8), 200)
        }
        do {
            _ = try await conflicting.approve(first, device: refreshed)
            fatalError("Ambiguous workstation accepted")
        } catch RelayFailure.invalidData {}
        let wrongKey = try Enrollment(payload: qr.replacingOccurrences(of: key, with: secret), origin: client.origin)
        do {
            _ = try await client.approve(wrongKey, device: refreshed)
            fatalError("QR and approved public keys differ")
        } catch RelayFailure.invalidData {}
        let obsolete = try RelayClient(origin) { _ in (Data(), 410) }
        do {
            _ = try await obsolete.approve(pairing, device: refreshed)
            fatalError("Expired pairing accepted")
        } catch PairingFailure.obsolete {}
        try await client.logout(refreshed.tokens)

        let setup = try RelayClient(origin) { request in
            let path = request.url?.path
            switch path {
            case "/auth/totp/enroll":
                return (Data(#"{"secret":"test-secret"}"#.utf8), 200)
            case "/auth/totp/confirm":
                return (Data(#"{"recovery_codes":["backup"],"access_token":"a","refresh_token":"b","expires_at_ms":4}"#.utf8), 200)
            case "/auth/token/exchange":
                return (Data(#"{"access_token":"a","refresh_token":"b","expires_at_ms":4,"user_id":"user"}"#.utf8), 200)
            default:
                fatalError("Unexpected enrollment request")
            }
        }
        guard case .authenticated = try await setup.exchange("direct") else { fatalError("Expected direct login") }
        let totpSecret = try await setup.enroll(ticket: "setup")
        precondition(totpSecret == "test-secret")
        let (_, codes) = try await setup.verify(ticket: "setup", code: "123456", enrolling: true)
        precondition(codes == ["backup"])
        print("Relay contract passed")
    }
    private static func verifyNotification(_ device: DeviceSession, bridge: String) throws {
        let station = AlertDestination.stationKey(device: device, stationID: bridge)
        let row: Fields = ["tool": "codex", "id": "sample-sid", "instance_id": "sample-instance",
                           "conversation": ["id": "sample-conversation"], "backend": 3,
                           "title": "sample-title", "cwd": "/sample-folder"]
        let entry = RemoteEntry(row)
        let request: Fields = ["request_id": "sample-request", "kind": 1, "detail": "sample-command"]
        let route = AlertDestination(id: UUID().uuidString, station: station, entry: entry,
                                     conversation: entry.conversation, request: request)
        let encoded = try JSONEncoder().encode(route)
        let restored = try JSONDecoder().decode(AlertDestination.self, from: encoded)
        let representation = String(decoding: encoded, as: UTF8.self)
        precondition(!representation.contains("sample-") && !representation.contains(bridge))
        precondition(restored == route && restored.needsRequest && restored.valid(at: .now))
        precondition(!restored.valid(at: restored.created.addingTimeInterval(86400)))
        precondition(restored.matches(entry, conversation: entry.conversation) && restored.matches(request))
        precondition(!restored.matches(entry, conversation: "other") && !restored.matches(entry, conversation: ""))
        for key in ["tool", "id", "instance_id"] {
            var replaced = row
            replaced[key] = "different"
            precondition(!restored.matches(RemoteEntry(replaced), conversation: entry.conversation))
        }
        precondition(!restored.matches(["request_id": "sample-request", "kind": 1, "resolved": true]))
        precondition(!restored.matches(["request_id": "sample-request", "kind": 2]))
        precondition(!restored.matches(["request_id": "another-request", "kind": 1]))
        let other = DeviceSession(origin: device.origin, privateKey: Data(),
            tokens: RelayTokens(access_token: "a", refresh_token: "r", expires_at_ms: 5, device_id: "other", user_id: "user"))
        precondition(station != AlertDestination.stationKey(device: device, stationID: "other"))
        precondition(station != AlertDestination.stationKey(device: other, stationID: bridge))
        let finished = AlertDestination(id: UUID().uuidString, station: station, entry: entry,
                                        conversation: entry.conversation)
        precondition(!finished.needsRequest && !finished.matches(request))
    }

}
