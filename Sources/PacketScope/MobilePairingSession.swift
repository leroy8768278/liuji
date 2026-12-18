import Foundation

/// One invitation, claimed by the first valid browser POST. GETs (including
/// camera link previews) never reserve a phone or start the proxy.
struct MobilePairingSession {
    static let lifetime = 300
    private let interface: MobileProxyInterface
    let restrictedTo: String?
    let url: URL
    let expiresAt: Date
    let code = String(format: "%06d", Int.random(in: 0...999_999))
    private(set) var pageRequested = false
    private(set) var clientAddress: String?
    private(set) var isCrossSubnet = false
    private(set) var android = false
    private(set) var approvedID: UUID?
    private(set) var consumed = false
    private let authority: String
    private let token = UUID().uuidString.lowercased()
    private let password: MobileProxyPassword

    init(interface: MobileProxyInterface, port: UInt16, now: Date = Date(), restrictedTo: String? = nil) throws {
        if let restrictedTo, interface.validateClientAddress(restrictedTo, restrictedTo: restrictedTo) != nil {
            throw URLError(.badURL)
        }
        self.restrictedTo = restrictedTo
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
        // Approval pins this one session to the authenticated POST's socket IP.
        let pin = isCrossSubnet ? clientAddress : restrictedTo
        let configuration = try MobileProxyConfiguration(interface: interface, clientAddress: clientAddress,
                                                         pairingPassword: password, setup: setup, restrictedTo: pin)
        approvedID = configuration.id
        return configuration
    }

    mutating func respond(peer: String, head: Data, active: MobileProxyConfiguration? = nil,
                          proxyPort: UInt16? = nil, now: Date = Date()) -> Data {
        guard !consumed, now < expiresAt,
              let scope = interface.pairingScope(for: peer, restrictedTo: restrictedTo),
              clientAddress == nil || clientAddress == peer,
              let block = try? HTTPHeaderBlock(head),
              block.values("host") == [authority],
              block.values("upgrade").isEmpty, block.values("transfer-encoding").isEmpty,
              block.values("content-length").isEmpty || block.values("content-length") == ["0"] else {
            return Self.rejected
        }
        // Some clients send absolute-form requests while a Wi-Fi proxy is set.
        // Match the exact local target without normalizing paths or forwarding.
        let parts = block.startLine.split(separator: " ", omittingEmptySubsequences: false)
        let origins = block.values("origin")
        guard parts.count == 3, parts[2] == "HTTP/1.1",
              parts[1] == "/pair" || parts[1] == "http://\(authority)/pair",
              origins.isEmpty || origins == ["http://\(authority)"] else { return Self.rejected }
        if parts[0] == "GET" {
            pageRequested = true
            return Self.page
        }
        guard parts[0] == "POST", block.values("x-liuji-token") == [token] else { return Self.rejected }

        if clientAddress == nil {
            isCrossSubnet = scope == .routed
            android = block.values("x-liuji-platform") == ["android"]
            clientAddress = peer
        }
        guard let active, active.id == approvedID, let proxyPort, proxyPort > 0 else {
            return Self.json("202 Accepted", ["code": code])
        }
        consumed = true
        var fields = active.setup?.browserFields ?? [:]
        if let pin = active.restrictedTo { fields["pinnedClient"] = pin }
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
