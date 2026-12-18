import Foundation
import Network
import Security
import XCTest
@testable import PacketScope

final class MobileHTTPSRouteTests: XCTestCase {
    func testAuthorizedHostMustBeExactAndNeedsMobileCA() throws {
        let route = try OwnedHTTPSRoute(host: " API.Test.Example ", port: 8443)
        XCTAssertEqual(route.host, "api.test.example")
        XCTAssertEqual(route.port, 8443)
        XCTAssertTrue(route.requiresMobileAuthority)
        XCTAssertNil(route.identity)
        XCTAssertThrowsError(try route.serverParameters())
        for host in ["", "*", "*.example", "api.*.example", "https://api.example",
                     "api.example:443", "api.example/path", "a..example", ".example", "api.example."] {
            XCTAssertThrowsError(try OwnedHTTPSRoute(host: host, port: 443), host)
        }
        XCTAssertThrowsError(try OwnedHTTPSRoute(host: "api.test.example", port: 0))
    }

    func testEphemeralMobileIdentityIsBoundToIssuerAndSingleHost() throws {
        let ca = try MobileCertificateAuthority()
        let other = try MobileCertificateAuthority()
        let route = try OwnedHTTPSRoute(host: "api.test.example", port: 443)
        let anotherRoute = try OwnedHTTPSRoute(host: "other.test.example", port: 443)
        let identity = try ca.identity(for: route)
        XCTAssertNoThrow(try route.serverParameters(mobileIdentity: identity))
        let leaf = try certificate(identity)
        let cached = try certificate(ca.identity(for: route))
        XCTAssertEqual(SecCertificateCopyData(leaf) as Data, SecCertificateCopyData(cached) as Data)
        let otherLeaf = try certificate(other.identity(for: route))
        XCTAssertNotEqual(SecCertificateCopyData(leaf) as Data, SecCertificateCopyData(otherLeaf) as Data)
        XCTAssertTrue(try route.validatesOrigin(trust(leaf, anchor: ca)))
        XCTAssertFalse(try anotherRoute.validatesOrigin(trust(leaf, anchor: ca)))
        XCTAssertFalse(try route.validatesOrigin(trust(leaf, anchor: other)))
        XCTAssertFalse(try route.validatesOrigin(trust(leaf, anchor: nil)))
        XCTAssertFalse(try route.validatesOrigin(trust(leaf, anchor: ca, existingHost: anotherRoute.host)))
        let unrelatedLeaf = try certificate(ca.identity(for: anotherRoute))
        XCTAssertTrue(try anotherRoute.validatesOrigin(trust(unrelatedLeaf, anchor: ca)))
        XCTAssertFalse(try route.validatesOrigin(trust(unrelatedLeaf, anchor: ca)))
    }

    func testMobileIdentitySupportsExactIPAddress() throws {
        let ca = try MobileCertificateAuthority()
        let route = try OwnedHTTPSRoute(host: "192.168.11.11", port: 443)
        let wrong = try OwnedHTTPSRoute(host: "192.168.11.12", port: 443)
        let leaf = try certificate(ca.identity(for: route))
        XCTAssertTrue(try route.validatesOrigin(trust(leaf, anchor: ca)))
        XCTAssertFalse(try wrong.validatesOrigin(trust(leaf, anchor: ca)))
    }

    @MainActor
    func testSettingsOnlyMatchConfiguredHostAndPort() throws {
        let settings = OwnedHTTPSSettings()
        var active = [OwnedHTTPSRoute]()
        settings.onChange = { active = $0 }
        try settings.add(host: "api.test.example", port: 8443)
        XCTAssertTrue(settings.isEnabled(host: "API.TEST.EXAMPLE", port: 8443))
        XCTAssertFalse(settings.isEnabled(host: "api.test.example", port: 443))
        XCTAssertFalse(settings.isEnabled(host: "sub.api.test.example", port: 8443))
        XCTAssertFalse(settings.isEnabled(host: "api.test.example.invalid", port: 8443))
        XCTAssertEqual(active.count, 1)
        XCTAssertTrue(try XCTUnwrap(active.first).requiresMobileAuthority)
        settings.setEnabled(false)
        XCTAssertTrue(active.isEmpty)
        settings.setEnabled(true)
        try settings.add(host: "API.test.example", port: 8443)
        XCTAssertEqual(active.count, 1)
        settings.remove(id: try XCTUnwrap(active.first).id)
        XCTAssertTrue(active.isEmpty)
    }

    private func certificate(_ identity: sec_identity_t) throws -> SecCertificate {
        let reference = try XCTUnwrap(sec_identity_copy_ref(identity)?.takeRetainedValue())
        var leaf: SecCertificate?
        XCTAssertEqual(SecIdentityCopyCertificate(reference, &leaf), errSecSuccess)
        return try XCTUnwrap(leaf)
    }

    private func trust(_ leaf: SecCertificate, anchor: MobileCertificateAuthority?,
                       existingHost: String? = nil) throws -> SecTrust {
        let policy = existingHost.map { SecPolicyCreateSSL(true, $0 as CFString) } ?? SecPolicyCreateBasicX509()
        var reference: SecTrust?
        XCTAssertEqual(SecTrustCreateWithCertificates(leaf, policy, &reference), errSecSuccess)
        let trust = try XCTUnwrap(reference)
        XCTAssertEqual(SecTrustSetNetworkFetchAllowed(trust, false), errSecSuccess)
        if let anchor {
            let root = try XCTUnwrap(SecCertificateCreateWithData(nil, anchor.certificateDER as CFData))
            XCTAssertEqual(SecTrustSetAnchorCertificates(trust, [root] as CFArray), errSecSuccess)
            XCTAssertEqual(SecTrustSetAnchorCertificatesOnly(trust, true), errSecSuccess)
        }
        return trust
    }
}
