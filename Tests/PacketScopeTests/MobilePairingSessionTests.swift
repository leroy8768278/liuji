import Foundation
import XCTest
@testable import PacketScope

final class MobilePairingSessionTests: XCTestCase {
    private let wifi = MobileProxyInterface(name: "fixture", address: "192.168.55.10", prefixLength: 24)
    private let phone = "192.168.55.24"
    private let other = "192.168.55.25"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private var authority: String { "\(wifi.address):51888" }

    private func invitation() throws -> MobilePairingSession {
        try MobilePairingSession(interface: wifi, port: 51888, now: now)
    }

    private func request(_ session: MobilePairingSession, target: String = "/pair") throws -> Data {
        let token = try XCTUnwrap(session.url.fragment?.split(separator: ".").first)
        let lines = ["POST \(target) HTTP/1.1", "Host: \(authority)", "Origin: http://\(authority)",
                     "X-Liuji-Token: \(token)", "Content-Length: 0"]
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    private func body(_ response: Data, status: Int, line: UInt = #line) throws -> Data {
        XCTAssertTrue(response.starts(with: "HTTP/1.1 \(status) ".utf8), line: line)
        let end = try XCTUnwrap(response.range(of: Data("\r\n\r\n".utf8)), line: line)
        XCTAssertNotNil(response[..<end.lowerBound].range(of: Data("Cache-Control: no-store".utf8)), line: line)
        return response.subdata(in: end.upperBound..<response.endIndex)
    }

    func testAbsoluteLocalPairingTargetUsesTheSameInvitation() throws {
        var session = try invitation()
        let absolute = "http://\(authority)/pair"
        XCTAssertFalse(session.pageRequested)
        for target in [absolute, "/pair"] {
            let get = Data("GET \(target) HTTP/1.1\r\nHost: \(authority)".utf8)
            let page = try body(session.respond(peer: other, head: get, now: now), status: 200)
            XCTAssertEqual(page, Data(MobilePairingPage.html.utf8))
            XCTAssertTrue(session.pageRequested)
            XCTAssertNil(session.clientAddress)
        }
        let post = try request(session, target: absolute)
        let direct = try request(session)
        let pending = try body(session.respond(peer: phone, head: post, now: now), status: 202)
        XCTAssertEqual(try body(session.respond(peer: phone, head: direct, now: now), status: 202), pending)
        _ = try body(session.respond(peer: other, head: post, now: now), status: 404)
        let approved = try session.approve(now: now)
        _ = try body(session.respond(peer: phone, head: post, active: approved, proxyPort: 51234, now: now), status: 200)
        _ = try body(session.respond(peer: phone, head: direct, now: now), status: 404)
    }

    func testAbsolutePairingTargetsDoNotRelaxHostOriginTokenOrPeerChecks() throws {
        var session = try invitation()
        let base = "http://\(authority)"
        for target in ["http://example.invalid/pair", "http://\(wifi.address):51889/pair",
                       "https://\(authority)/pair", "http://user@\(authority)/pair", "\(base)/pair/",
                       "\(base)/pair?extra", "\(base)/pair#fragment", "\(base)/other/../pair", "\(base)/%70air"] {
            let get = Data("GET \(target) HTTP/1.1\r\nHost: \(authority)".utf8)
            let post = try request(session, target: target)
            for head in [get, post] {
                _ = try body(session.respond(peer: phone, head: head, now: now), status: 404)
            }
        }
        let post = try request(session, target: "\(base)/pair")
        let header = String(decoding: post, as: UTF8.self)
        for invalid in [
            header.replacingOccurrences(of: "Host: \(authority)", with: "Host: example.invalid"),
            header.replacingOccurrences(of: "Origin: \(base)", with: "Origin: http://example.invalid"),
            header.replacingOccurrences(of: "X-Liuji-Token: ", with: "X-Liuji-Token: invalid-"),
            header + "\r\nHost: \(authority)"
        ] {
            for peer in [phone, "192.168.56.20"] {
                _ = try body(session.respond(peer: peer, head: Data(invalid.utf8), now: now), status: 404)
            }
        }
        _ = try body(session.respond(peer: "172.20.8.11", head: post, now: now), status: 404)
        XCTAssertFalse(session.pageRequested)
        XCTAssertNil(session.clientAddress)
        _ = try body(session.respond(peer: "192.168.56.20", head: post, now: now), status: 202)
        XCTAssertTrue(session.isCrossSubnet)
        XCTAssertEqual(session.clientAddress, "192.168.56.20")
    }

    func testOnlyApprovedPhoneReceivesSettingsOnceWhenItsProxyIsReady() throws {
        var session = try invitation()
        let fragment = try XCTUnwrap(session.url.fragment)
        let prefix = try XCTUnwrap(fragment.split(separator: ".").last)
        XCTAssertTrue(session.url.absoluteString.hasPrefix("http://\(authority)/pair#"))
        XCTAssertEqual(prefix.count, 12)
        let get = Data("GET /pair HTTP/1.1\r\nHost: \(authority)".utf8)
        let page = try body(session.respond(peer: other, head: get, now: now), status: 200)
        XCTAssertTrue(session.pageRequested)
        XCTAssertFalse(page.isEmpty)
        for part in fragment.split(separator: ".") { XCTAssertNil(page.range(of: Data(part.utf8))) }
        XCTAssertNil(session.clientAddress)
        XCTAssertThrowsError(try session.approve(now: now))

        let head = try request(session)
        let pending = try body(session.respond(peer: phone, head: head, now: now), status: 202)
        XCTAssertEqual(session.clientAddress, phone)
        XCTAssertEqual(session.code.count, 6)
        XCTAssertTrue(session.code.allSatisfy(\.isNumber))
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: pending), ["code": session.code])
        _ = try body(session.respond(peer: other, head: head, now: now), status: 404)
        let approved = try session.approve(now: now)
        XCTAssertEqual(approved.clientAddress, phone)
        XCTAssertThrowsError(try session.approve(now: now))
        let unrelated = try MobileProxyConfiguration(interface: wifi, clientAddress: phone)
        let notReady: [(MobileProxyConfiguration, UInt16?)] = [(approved, nil), (approved, 0), (unrelated, 51234)]
        for (active, port) in notReady {
            let response = session.respond(peer: phone, head: head, active: active, proxyPort: port, now: now)
            XCTAssertEqual(try body(response, status: 202), pending)
        }
        func poll(_ peer: String) -> Data {
            session.respond(peer: peer, head: head, active: approved, proxyPort: 51234, now: now)
        }
        _ = try body(poll(other), status: 404)
        let settings = try body(poll(phone), status: 200)
        let fields = try XCTUnwrap(JSONSerialization.jsonObject(with: settings) as? [String: Any])
        XCTAssertEqual(fields["host"] as? String, wifi.address)
        XCTAssertEqual(fields["port"] as? Int, 51234)
        XCTAssertEqual(fields["username"] as? String, approved.username)
        XCTAssertEqual(String(prefix) + (try XCTUnwrap(fields["passwordSuffix"] as? String)), approved.password)
        XCTAssertNil(settings.range(of: Data(approved.password.utf8)))
        _ = try body(poll(phone), status: 404)
    }

    func testInvalidRequestsCannotClaimInvitation() throws {
        var session = try invitation()
        let head = try request(session)
        let header = String(decoding: head, as: UTF8.self)
        let token = try XCTUnwrap(session.url.fragment?.split(separator: ".").first)
        for invalid in [
            "POST /pair HTTP/1.1\r\nHost: \(authority)",
            header + "\r\nHost: \(authority)",
            header + "\r\nX-Liuji-Token: \(token)",
            header + "\r\nTransfer-Encoding: chunked",
            header.replacingOccurrences(of: "Host: \(authority)", with: "Host: example.invalid"),
            header.replacingOccurrences(of: "http://\(authority)", with: "http://example.invalid"),
            header.replacingOccurrences(of: "Content-Length: 0", with: "Content-Length: 1"),
            header.replacingOccurrences(of: "/pair ", with: "/pair?extra ")
        ] {
            for peer in [phone, "192.168.56.20"] {
                _ = try body(session.respond(peer: peer, head: Data(invalid.utf8), now: now), status: 404)
            }
        }
        _ = try body(session.respond(peer: "192.168.56.255", head: head, now: now), status: 404)
        XCTAssertNil(session.clientAddress)
    }

    func testRefreshAndExpiryRevokeTheInvitation() throws {
        var session = try invitation()
        var fresh = try invitation()
        let head = try request(session)
        XCTAssertEqual(session.expiresAt.timeIntervalSince(now), 300)
        _ = try body(fresh.respond(peer: phone, head: head, now: now), status: 404)
        XCTAssertNil(fresh.clientAddress)
        _ = try body(session.respond(peer: phone, head: head, now: now), status: 202)
        let expiry = session.expiresAt
        var pending = session
        XCTAssertThrowsError(try pending.approve(now: expiry))
        let approved = try session.approve(now: now)
        _ = try body(session.respond(peer: phone, head: head, active: approved, proxyPort: 51234, now: expiry), status: 404)
    }
}
