import Foundation
import XCTest
@testable import PacketScope

final class MobileLabTests: XCTestCase {
    let wifi = MobileProxyInterface(name: "fixture", address: "172.20.157.10", prefixLength: 22)

    func testExplicitPeersAcrossRoutedSubnetsAndSameName() throws {
        let first = try MobileLabAccess.registered([], name: "QA", address: "172.20.140.20", on: wifi)
        let both = try MobileLabAccess.registered(first, name: "QA", address: "172.20.157.54", on: wifi)
        let access = try MobileLabAccess(interface: wifi, devices: both)
        XCTAssertEqual(access.peers.count, 2)
        XCTAssertNotEqual(first[0].id, both[1].id)
        XCTAssertNil(access.peers["172.20.157.55"])
        let renamed = try MobileLabAccess.registered(both, name: "Pixel", address: first[0].address, on: wifi)
        XCTAssertEqual(renamed.count, 2)
        XCTAssertEqual(renamed[0].id, first[0].id)
        XCTAssertEqual(renamed[0].name, "Pixel")
        XCTAssertThrowsError(try MobileLabAccess(interface: wifi, devices: both + first))
    }

    func testInvalidAndAmbiguousAddressesFailClosed() throws {
        for address in ["127.0.0.1", "0.0.0.0", "8.8.8.8", wifi.address, "172.20.156.0",
                        "172.20.159.255", "172.20.155.255", "172.20.157.54/22", "172.20.*.*", ""] {
            XCTAssertThrowsError(try MobileLabAccess.registered([], name: "iOS", address: address, on: wifi))
        }
        for name in ["ios\nandroid", String(repeating: "x", count: 33)] {
            XCTAssertThrowsError(try MobileLabAccess.registered([], name: name, address: "172.20.157.54", on: wifi))
        }
        XCTAssertTrue(try MobileLabAccess(interface: wifi, devices: []).peers.isEmpty)
    }

    func testCertificatePageAndDownloadsAreStrictlyLocal() throws {
        let authority = try MobileCertificateAuthority()
        let portal = try MobileLabPortal(authority: authority)
        let host = wifi.address + ":8899"
        func route(_ target: String, _ method: String = "GET", _ hosts: [String]? = nil) -> MobileCertificateDownload.Route {
            MobileLabPortal.route(current: portal, host: wifi.address, port: 8899, method: method,
                                  target: target, hosts: hosts ?? [host])
        }
        for url in ["/ca", "http://" + host + "/ca"] {
            guard case let .download(html) = route(url) else { return XCTFail("Missing local page") }
            XCTAssertTrue(String(decoding: html.data, as: UTF8.self).contains(authority.fingerprint))
            guard case let .download(crt) = route(url + "/android", "HEAD") else { return XCTFail("Missing CRT") }
            XCTAssertEqual(crt.data, authority.certificateDER)
        }
        for invalid in [route("/ca", "POST"), route("/ca", "GET", [host, host]),
                        route("http://other.test/ca"), route("/ca/key"), route(host, "CONNECT"),
                        MobileLabPortal.route(current: nil, host: wifi.address, port: 8899,
                                              method: "GET", target: "/ca", hosts: [host])] {
            guard case .notFound = invalid else { return XCTFail("Invalid CA endpoint accepted") }
        }
        guard case .proxy = route("http://other.test/ca", "GET", ["other.test"]) else {
            return XCTFail("Remote hosts must not receive the local page")
        }
    }
}
