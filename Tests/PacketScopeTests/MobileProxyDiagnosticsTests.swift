import Foundation
import XCTest
@testable import PacketScope

final class MobileProxyDiagnosticsTests: XCTestCase {
    func testOnlyMatchingSocketAdvancesPastPeerRejection() {
        var diagnostics = MobileProxyDiagnostics()
        XCTAssertFalse(diagnostics.warning)
        diagnostics.record(.peerRejected)
        XCTAssertTrue(diagnostics.warning)
        XCTAssertTrue(diagnostics.message.contains("IPv4"))

        diagnostics.record(.connected)
        XCTAssertFalse(diagnostics.warning)
        let connected = diagnostics
        diagnostics.record(.peerRejected)
        XCTAssertEqual(diagnostics, connected)
        diagnostics.record(.authenticated)
        XCTAssertNotEqual(diagnostics, connected)
    }

    func testAuthenticationRequiresExactlyOneCorrectHeader() throws {
        let wifi = MobileProxyInterface(name: "fixture", address: "192.168.55.10", prefixLength: 24)
        let mobile = try MobileProxyConfiguration(interface: wifi, clientAddress: "192.168.55.20")
        let header = "Basic " + Data("\(mobile.username):\(mobile.password)".utf8).base64EncodedString()
        XCTAssertEqual(mobile.authenticationEvent([]), .authenticationMissing)
        XCTAssertEqual(mobile.authenticationEvent(["Basic malformed"]), .authenticationInvalid)
        XCTAssertEqual(mobile.authenticationEvent([header, header]), .authenticationInvalid)
        XCTAssertEqual(mobile.authenticationEvent([header]), .authenticated)

        var diagnostics = MobileProxyDiagnostics()
        for failure in [MobileProxyEvent.authenticationMissing, .authenticationInvalid] {
            let before = diagnostics
            diagnostics.record(failure)
            XCTAssertNotEqual(diagnostics.message, before.message)
            XCTAssertTrue(diagnostics.warning)
            XCTAssertTrue(diagnostics.message.contains("407"))
            let rejected = diagnostics
            diagnostics.record(.connected)
            diagnostics.record(.peerRejected)
            XCTAssertEqual(diagnostics, rejected)
        }
    }

    func testRecoveryAndRepeatedConnectionsDoNotRegressPublishedSession() {
        var diagnostics = MobileProxyDiagnostics()
        diagnostics.record(.authenticationMissing)
        diagnostics.record(.authenticated)
        XCTAssertFalse(diagnostics.warning)
        let authenticated = diagnostics
        diagnostics.record(.sessionPublished)
        XCTAssertNotEqual(diagnostics, authenticated)
        let published = diagnostics
        for event in [MobileProxyEvent.connected, .authenticated, .sessionPublished, .peerRejected] {
            diagnostics.record(event)
            XCTAssertEqual(diagnostics, published)
        }
        diagnostics.record(.authenticationInvalid)
        XCTAssertTrue(diagnostics.warning)
    }
}
