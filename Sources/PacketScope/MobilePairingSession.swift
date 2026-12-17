import Foundation

/// One invitation, claimed by the first valid browser POST. GETs (including
/// camera link previews) never reserve a phone or start the proxy.
struct MobilePairingSession {
    static let lifetime = 300
    private let interface: MobileProxyInterface
    let url: URL
    let expiresAt: Date
    let code = String(format: "%06d", Int.random(in: 0...999_999))
    private(set) var clientAddress: String?
    private(set) var android = false
    private(set) var approvedID: UUID?
    private(set) var consumed = false
    private let authority: String
    private let token = UUID().uuidString.lowercased()
    private let password: MobileProxyPassword

    init(interface: MobileProxyInterface, port: UInt16, now: Date = Date()) throws {
        self.interface = interface
        authority = "\(interface.address):\(port)"
        expiresAt = now.addingTimeInterval(TimeInterval(Self.lifetime))
        password = try MobileProxyPassword()
        // The fragment stays in the browser. Neither the QR nor the approval
        // response alone contains the proxy password. Use a trusted LAN (HTTP).
        guard port > 0, let url = URL(string: "http://\(authority)/pair#\(token).\(password.value.prefix(12))") else {
            throw URLError(.badURL)
        }
        self.url = url
    }

    mutating func approve(network: MobileWiFiOptions = .init(), now: Date = Date()) throws -> MobileProxyConfiguration {
        guard now < expiresAt, approvedID == nil, let clientAddress else { throw URLError(.cancelled) }
        let setup = try MobileAutoSetup(code: code, network: network, android: android, now: now)
        let configuration = try MobileProxyConfiguration(interface: interface, clientAddress: clientAddress,
                                                         pairingPassword: password, setup: setup)
        approvedID = configuration.id
        return configuration
    }

    mutating func respond(peer: String, head: Data, active: MobileProxyConfiguration? = nil,
                          proxyPort: UInt16? = nil, now: Date = Date()) -> Data {
        guard !consumed, now < expiresAt, interface.validateClientAddress(peer) == nil,
              clientAddress == nil || clientAddress == peer,
              let block = try? HTTPHeaderBlock(head),
              block.values("host") == [authority],
              block.values("upgrade").isEmpty, block.values("transfer-encoding").isEmpty,
              block.values("content-length").isEmpty || block.values("content-length") == ["0"] else {
            return Self.rejected
        }
        if block.startLine == "GET /pair HTTP/1.1" {
            return Self.page
        }
        let origins = block.values("origin")
        guard block.startLine == "POST /pair HTTP/1.1",
              origins.isEmpty || origins == ["http://\(authority)"],
              block.values("x-liuji-token") == [token] else { return Self.rejected }

        if clientAddress == nil {
            android = block.values("x-liuji-platform") == ["android"]
            clientAddress = peer
        }
        guard let active, active.id == approvedID, let proxyPort, proxyPort > 0 else {
            return Self.json("202 Accepted", ["code": code])
        }
        consumed = true
        var fields = active.setup?.browserFields ?? [:]
        fields["host"] = active.listenAddress
        fields["port"] = Int(proxyPort)
        fields["username"] = active.username
        fields["passwordSuffix"] = String(active.password.dropFirst(12))
        return Self.json("200 OK", fields)
    }

    static let rejected = response("404 Not Found", type: "text/plain", body: Data())
    private static let page = response("200 OK", type: "text/html; charset=utf-8", body: Data(MobilePairingPage.html.utf8))

    private static func json(_ status: String, _ payload: [String: Any]) -> Data {
        guard let body = try? JSONSerialization.data(withJSONObject: payload) else { return rejected }
        return response(status, type: "application/json", body: body)
    }

    private static func response(_ status: String, type: String, body: Data) -> Data {
        let lines = [
            "HTTP/1.1 " + status, "Content-Type: " + type, "Content-Length: \(body.count)",
            "Cache-Control: no-store", "Referrer-Policy: same-origin", "X-Content-Type-Options: nosniff",
            "Content-Security-Policy: default-src 'none'; connect-src 'self'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; frame-ancestors 'none'; base-uri 'none'; form-action 'none'",
            "Connection: close", "", ""
        ]
        return Data(lines.joined(separator: "\r\n").utf8) + body
    }
}
