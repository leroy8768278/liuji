import Foundation
import XCTest
@testable import PacketScope

final class MobilePinnedPeerTests: XCTestCase {
    private let wifi = MobileProxyInterface(name: "fixture", address: "172.20.4.10", prefixLength: 22)
    private let phone = "172.20.8.11"
    private let local = "172.20.7.254"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let proxyPort: UInt16 = 51234
    private var authority: String { "\(wifi.address):51888" }

    func testManualCrossSubnetConfigurationRequiresExplicitPinAndExcludesAllOtherPeers() throws {
        XCTAssertNotNil(wifi.validateClientAddress(phone))
        XCTAssertThrowsError(try MobileProxyConfiguration(interface: wifi, clientAddress: phone))
        XCTAssertNil(wifi.validateClientAddress(phone, restrictedTo: phone))
        let config = try MobileProxyConfiguration(interface: wifi, clientAddress: phone, restrictedTo: phone)
        XCTAssertEqual(config.clientAddress, phone)
        XCTAssertEqual(config.listenAddress, wifi.address)

        for other in [local, "172.20.8.12"] {
            XCTAssertNotNil(wifi.validateClientAddress(other, restrictedTo: phone), other)
            XCTAssertThrowsError(try MobileProxyConfiguration(interface: wifi, clientAddress: other, restrictedTo: phone))
        }
        XCTAssertNotNil(wifi.validateClientAddress(local, restrictedTo: "invalid"))
    }

    func testManualPinsAndScansUseActualLocalMaskAndConservativeRemoteHostChecks() throws {
        var session = try MobilePairingSession(interface: wifi, port: 51888, now: now)
        let get = Data("GET /pair HTTP/1.1\r\nHost: \(authority)".utf8)
        let post = try androidRequest(session)
        // These are usable hosts inside the Mac's /22, despite their last octet.
        for peer in ["172.20.4.255", "172.20.5.0", local] {
            XCTAssertNil(wifi.validateClientAddress(peer), peer)
            XCTAssertNil(wifi.validateClientAddress(peer, restrictedTo: peer), peer)
        }
        for peer in [wifi.address, "172.20.4.0", "172.20.7.255", "172.20.9.0", "172.20.9.255",
                     "127.0.0.1", "169.254.1.1", "172.15.8.11", "172.32.8.11", "10.0.0.1", "192.168.1.1",
                     "203.0.113.1", "::1", "::ffff:172.20.8.11", "172.20.8.11/22", "172.20.8.256", ""] {
            XCTAssertNotNil(wifi.validateClientAddress(peer, restrictedTo: peer), peer)
            XCTAssertThrowsError(try MobileProxyConfiguration(interface: wifi, clientAddress: peer, restrictedTo: peer), peer)
            for head in [get, post] {
                XCTAssertEqual(session.respond(peer: peer, head: head, now: now), MobilePairingSession.rejected, peer)
            }
        }
        XCTAssertFalse(session.pageRequested)
        XCTAssertNil(session.clientAddress)
    }

    func testPinsCanSpanSubnetsWithinEachPrivateBlock() {
        for (server, peer) in [("10.1.2.3", "10.249.8.11"), ("172.16.1.2", "172.31.8.11"),
                               ("192.168.1.2", "192.168.254.11")] {
            let network = MobileProxyInterface(name: "fixture", address: server, prefixLength: 24)
            XCTAssertNotNil(network.validateClientAddress(peer), peer)
            XCTAssertNil(network.validateClientAddress(peer, restrictedTo: peer), peer)
        }
    }

    private func androidRequest(_ session: MobilePairingSession) throws -> Data {
        let token = try XCTUnwrap(session.url.fragment?.split(separator: ".").first)
        let lines = ["POST /pair HTTP/1.1", "Host: \(authority)", "Origin: http://\(authority)",
                     "X-Liuji-Token: \(token)", "X-Liuji-Platform: android", "Content-Length: 0"]
        return Data(lines.joined(separator: "\r\n").utf8)
    }

    private func decodePayload(_ response: Data, status: Int) throws -> [String: Any] {
        XCTAssertTrue(response.starts(with: "HTTP/1.1 \(status) ".utf8))
        let split = try XCTUnwrap(response.range(of: HTTPHeaderBlock.delimiter))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: response[split.upperBound...]) as? [String: Any])
    }

    func testOnlyPinnedAndroidCanClaimApprovalAndRedeemOnceAcrossSubnets() throws {
        var session = try MobilePairingSession(interface: wifi, port: 51888, now: now, restrictedTo: phone)
        let get = Data("GET /pair HTTP/1.1\r\nHost: \(authority)".utf8)
        let post = try androidRequest(session)
        for other in [local, "172.20.8.12"] {
            for head in [get, post] {
                XCTAssertEqual(session.respond(peer: other, head: head, now: now), MobilePairingSession.rejected)
            }
        }
        XCTAssertFalse(session.pageRequested)
        XCTAssertNil(session.clientAddress)
        XCTAssertFalse(session.android)
        XCTAssertThrowsError(try session.approve(now: now))

        try assertSingleScanApproval(session: &session)
    }

    func testDefaultScanAutomaticallyPinsTheFirstValidCrossSubnetPost() throws {
        var session = try MobilePairingSession(interface: wifi, port: 51888, now: now)
        let preview = Data("GET /pair HTTP/1.1\r\nHost: \(authority)".utf8)
        let invalid = Data("POST /pair HTTP/1.1\r\nHost: \(authority)\r\nX-Liuji-Token: invalid".utf8)
        XCTAssertTrue(session.respond(peer: local, head: preview, now: now).starts(with: "HTTP/1.1 200 ".utf8))
        XCTAssertEqual(session.respond(peer: "172.20.8.12", head: invalid, now: now), MobilePairingSession.rejected)
        XCTAssertNil(session.clientAddress)
        try assertSingleScanApproval(session: &session)
    }

    private func assertSingleScanApproval(session: inout MobilePairingSession) throws {
        let originalURL = session.url
        let forwarded = "\r\nX-Forwarded-For: 172.20.8.66"
        let get = Data("GET /pair HTTP/1.1\r\nHost: \(authority)\(forwarded)".utf8)
        let post = try androidRequest(session) + Data(forwarded.utf8)
        let page = session.respond(peer: phone, head: get, now: now)
        XCTAssertTrue(page.starts(with: "HTTP/1.1 200 ".utf8))
        XCTAssertNotNil(page.range(of: Data(MobilePairingPage.html.utf8)))
        for part in try XCTUnwrap(originalURL.fragment).split(separator: ".") {
            XCTAssertNil(page.range(of: Data(part.utf8)))
        }
        XCTAssertTrue(session.pageRequested)
        XCTAssertNil(session.clientAddress)
        XCTAssertThrowsError(try session.approve(now: now))
        let pending = session.respond(peer: phone, head: post, now: now)
        let fields = try decodePayload(pending, status: 202)
        XCTAssertEqual(fields.keys.sorted(), ["code"])
        XCTAssertEqual(fields["code"] as? String, session.code)
        XCTAssertEqual(session.clientAddress, phone)
        XCTAssertTrue(session.isCrossSubnet)
        XCTAssertTrue(session.android)
        XCTAssertNil(session.approvedID)
        for other in [local, "172.20.8.12", "172.20.8.66"] {
            for head in [get, post] {
                XCTAssertEqual(session.respond(peer: other, head: head, now: now), MobilePairingSession.rejected)
            }
        }
        let unrelated = try MobileProxyConfiguration(interface: wifi, clientAddress: phone, restrictedTo: phone)
        XCTAssertEqual(session.respond(peer: phone, head: post, active: unrelated, proxyPort: proxyPort, now: now), pending)
        let config = try session.approve(now: now)
        XCTAssertEqual(config.clientAddress, phone)
        XCTAssertEqual(config.restrictedTo, phone)
        XCTAssertEqual(session.respond(peer: phone, head: post, active: config, now: now), pending)
        let wrong = session.respond(peer: local, head: post, active: config, proxyPort: proxyPort, now: now)
        XCTAssertEqual(wrong, MobilePairingSession.rejected)
        XCTAssertFalse(session.consumed)
        let response = session.respond(peer: phone, head: post, active: config, proxyPort: proxyPort, now: now)
        let payload = try decodePayload(response, status: 200)
        XCTAssertEqual(payload["pinnedClient"] as? String, phone)
        XCTAssertEqual(payload["code"] as? String, session.code)
        XCTAssertTrue(session.url == originalURL)
        XCTAssertEqual(session.url.port, 51888)
        XCTAssertTrue(session.consumed)
        let replay = session.respond(peer: phone, head: post, active: config, proxyPort: proxyPort, now: now)
        XCTAssertEqual(replay, MobilePairingSession.rejected)

        let token = try XCTUnwrap(payload["setupToken"] as? String)
        let path = MobileAutoSetup.root + token + "/android"
        let block = try HTTPHeaderBlock(Data("GET \(path) HTTP/1.1\r\nHost: \(wifi.address):\(proxyPort)".utf8))
        func redeem() -> MobileAutoSetup.Route {
            MobileAutoSetup.route(configuration: config, port: proxyPort, method: "GET", target: path,
                                  block: block, now: now)
        }
        guard case let .download(file) = redeem() else { return XCTFail("Missing Android configuration") }
        let grant = try XCTUnwrap(JSONSerialization.jsonObject(with: file.data) as? [String: Any])
        XCTAssertEqual(grant["host"] as? String, wifi.address)
        XCTAssertEqual(grant["port"] as? Int, Int(proxyPort))
        XCTAssertEqual(grant["code"] as? String, session.code)
        guard case .notFound = redeem() else { return XCTFail("Android configuration was reusable") }
    }

    func testRemotePreviewDoesNotReserveAnOrdinaryLocalScan() throws {
        var session = try MobilePairingSession(interface: wifi, port: 51888, now: now)
        let post = try androidRequest(session)
        let get = Data("GET /pair HTTP/1.1\r\nHost: \(authority)".utf8)
        XCTAssertTrue(session.respond(peer: phone, head: get, now: now).starts(with: "HTTP/1.1 200 ".utf8))
        XCTAssertNil(session.clientAddress)
        XCTAssertTrue(session.respond(peer: local, head: post, now: now).starts(with: "HTTP/1.1 202 ".utf8))
        XCTAssertFalse(session.isCrossSubnet)
        XCTAssertEqual(session.respond(peer: phone, head: post, now: now), MobilePairingSession.rejected)
        let config = try session.approve(now: now)
        XCTAssertNil(config.restrictedTo)
        let response = session.respond(peer: local, head: post, active: config, proxyPort: proxyPort, now: now)
        XCTAssertNil(try decodePayload(response, status: 200)["pinnedClient"])
    }

    @MainActor
    func testRememberSelectionSurvivesSheetDismissalButNeverInheritsApproval() {
        let pairing = MobilePairingController()
        pairing.remember(phone, on: wifi)
        pairing.stop()
        XCTAssertEqual(pairing.restriction(on: wifi), phone)
        XCTAssertNil(pairing.restriction(on: MobileProxyInterface(name: "other", address: wifi.address, prefixLength: 22)))
        XCTAssertNil(pairing.restriction(on: MobileProxyInterface(name: wifi.name, address: "172.20.5.11", prefixLength: 22)))
        XCTAssertNil(pairing.restriction(on: MobileProxyInterface(name: wifi.name, address: wifi.address, prefixLength: 24)))
        XCTAssertNil(pairing.session)
        XCTAssertFalse(pairing.approved)
        XCTAssertNil(MobilePairingController().restriction(on: wifi))
        pairing.remember(nil, on: wifi)
        XCTAssertNil(pairing.restriction(on: wifi))
        pairing.remember("127.0.0.1", on: wifi)
        XCTAssertNil(pairing.restriction(on: wifi))
    }
}
