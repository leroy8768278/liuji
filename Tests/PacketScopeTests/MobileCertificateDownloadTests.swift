import Foundation
import Security
import XCTest
@testable import PacketScope

final class MobileCertificateDownloadTests: XCTestCase {
    private let wifi = MobileProxyInterface(name: "fixture", address: "192.168.55.10", prefixLength: 24)
    private let port: UInt16 = 51888
    private let start = Date(timeIntervalSince1970: 1_800_000_000)
    private var authority: String { "\(wifi.address):\(port)" }

    private func pair() throws -> MobileProxyConfiguration {
        try MobileProxyConfiguration(interface: wifi, clientAddress: "192.168.55.20")
    }

    private func rootDER() throws -> Data {
        var anchors: CFArray?
        XCTAssertEqual(SecTrustCopyAnchorCertificates(&anchors), errSecSuccess)
        let root = try XCTUnwrap((anchors as? [SecCertificate])?.first)
        return SecCertificateCopyData(root) as Data
    }

    func testDirectAndProxiedDownloadsContainOnlyThePublicCertificate() throws {
        let mobile = try pair()
        let der = try rootDER()
        let download = try MobileCertificateDownload(configuration: mobile, port: port, certificateDER: der, now: start)
        XCTAssertEqual(download.expiresAt.timeIntervalSince(start), 600)
        for url in [download.iosURL, download.androidURL] {
            XCTAssertEqual(url.host, wifi.address)
            XCTAssertEqual(url.port, Int(port))
            XCTAssertNil(url.user)
            XCTAssertNil(url.password)
            XCTAssertFalse(url.absoluteString.contains(mobile.password))
            for target in [url.path, url.absoluteString] {
                for method in ["GET", "HEAD"] {
                    let route = MobileCertificateDownload.route(current: download, configuration: mobile, port: port,
                        method: method, target: target, hosts: [authority], now: start.addingTimeInterval(599))
                    guard case let .download(file) = route else { return XCTFail("Missing certificate download") }
                    XCTAssertEqual(file.name, url.lastPathComponent)
                    if url == download.androidURL {
                        XCTAssertEqual(file.contentType, "application/x-x509-ca-cert")
                        XCTAssertEqual(file.data, der)
                    } else {
                        XCTAssertEqual(file.contentType, "application/x-apple-aspen-config")
                        let plist = try PropertyListSerialization.propertyList(from: file.data, format: nil)
                        let profile = try XCTUnwrap(plist as? [String: Any])
                        XCTAssertEqual(profile["PayloadType"] as? String, "Configuration")
                        let payloads = try XCTUnwrap(profile["PayloadContent"] as? [[String: Any]])
                        XCTAssertEqual(payloads.count, 1)
                        XCTAssertEqual(payloads.first?["PayloadType"] as? String, "com.apple.security.root")
                        XCTAssertEqual(payloads.first?["PayloadContent"] as? Data, der)
                        XCTAssertFalse(String(decoding: file.data, as: UTF8.self).contains(mobile.password))
                    }
                }
            }
        }
    }

    func testExpiredRefreshedMismatchedAndStoppedDownloadsAreNeverForwarded() throws {
        let mobile = try pair()
        let der = try rootDER()
        let first = try MobileCertificateDownload(configuration: mobile, port: port, certificateDER: der, now: start)
        let next = try MobileCertificateDownload(configuration: mobile, port: port, certificateDER: der, now: start)
        XCTAssertNotEqual(first.iosURL, next.iosURL)
        func reject(_ current: MobileCertificateDownload?, pair: MobileProxyConfiguration? = nil, port: UInt16? = nil,
                    method: String = "GET", target: String? = nil, hosts: [String]? = nil, now: Date? = nil, line: UInt = #line) {
            let route = MobileCertificateDownload.route(current: current, configuration: pair ?? mobile,
                port: port ?? self.port, method: method, target: target ?? first.iosURL.absoluteString,
                hosts: hosts ?? [authority], now: now ?? start)
            guard case .notFound = route else { return XCTFail("Expected a local rejection", line: line) }
        }
        reject(first, now: first.expiresAt)
        reject(next)
        reject(nil)
        reject(first, pair: try pair())
        reject(first, port: port + 1, target: first.iosURL.path, hosts: ["\(wifi.address):\(port + 1)"])
        reject(first, method: "POST")
        reject(first, hosts: [])
        reject(first, hosts: [authority, authority])
        reject(first, hosts: ["example.invalid"])
        reject(first, target: first.iosURL.path + "?extra")
        reject(first, target: "http://example.invalid" + first.iosURL.path, hosts: ["example.invalid"])

        let normal = MobileCertificateDownload.route(current: first, configuration: mobile, port: port,
            method: "GET", target: "http://example.invalid/home", hosts: ["example.invalid"], now: start)
        guard case .proxy = normal else { return XCTFail("Normal requests must still pass through proxy authentication") }
    }

    func testInvalidCertificateInputIsRejected() throws {
        let mobile = try pair()
        XCTAssertThrowsError(try MobileCertificateDownload(configuration: mobile, port: port, certificateDER: Data("invalid".utf8)))
        let der = try rootDER()
        XCTAssertThrowsError(try MobileCertificateDownload(configuration: mobile, port: port, certificateDER: der + der))
    }
}
