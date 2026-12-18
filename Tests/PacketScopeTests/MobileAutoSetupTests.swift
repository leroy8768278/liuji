import Foundation
import XCTest
@testable import PacketScope

final class MobileAutoSetupTests: XCTestCase {
    private let wifi = MobileProxyInterface(name: "fixture", address: "192.168.55.10", prefixLength: 24)
    private let phone = "192.168.55.20"
    private let port: UInt16 = 51234
    private let start = Date(timeIntervalSince1970: 1_800_000_000)

    private func approve(android: Bool = false, enterprise: Bool = false) throws -> MobileProxyConfiguration {
        var pairing = try MobilePairingSession(interface: wifi, port: 51888, now: start)
        let token = try XCTUnwrap(pairing.url.fragment?.split(separator: ".").first)
        let request = Data(["POST /pair HTTP/1.1", "Host: \(wifi.address):51888", "X-Liuji-Token: \(token)",
                            "X-Liuji-Platform: " + (android ? "android" : "ios")].joined(separator: "\r\n").utf8)
        _ = pairing.respond(peer: phone, head: request, now: start)
        let network = MobileWiFiOptions(ssid: "自测网络", enterprise: enterprise)
        let mobile = try pairing.approve(network: network, now: start)
        let response = pairing.respond(peer: phone, head: request, active: mobile, proxyPort: port, now: start)
        let split = try XCTUnwrap(response.range(of: HTTPHeaderBlock.delimiter))
        let payload = try XCTUnwrap(JSONSerialization.jsonObject(with: response[split.upperBound...]) as? [String: Any])
        let setup = try XCTUnwrap(mobile.setup)
        XCTAssertEqual(payload["setupToken"] as? String, setup.token)
        XCTAssertEqual(setup.token.count, 32)
        XCTAssertEqual(payload["code"] as? String, pairing.code)
        XCTAssertEqual(payload["enterprise"] as? Bool, enterprise)
        XCTAssertEqual(payload["ssid"] as? String, android || enterprise ? "" : "自测网络")
        XCTAssertNil(payload["password"])
        XCTAssertEqual(setup.expires.timeIntervalSince(start), 600)
        return mobile
    }

    private func route(_ config: MobileProxyConfiguration, _ name: String, method: String = "GET",
                       token: String? = nil, headers: [String] = [], now: Date? = nil,
                       origin: String = "") throws -> MobileAutoSetup.Route {
        let suffix = name == "status" ? name : (token ?? config.setup?.token ?? "") + "/" + name
        let path = origin + MobileAutoSetup.root + suffix
        let fields = ["\(method) \(path) HTTP/1.1", "Host: \(wifi.address):\(port)"] + headers
        let block = try HTTPHeaderBlock(Data(fields.joined(separator: "\r\n").utf8))
        return MobileAutoSetup.route(configuration: config, port: port, method: method, target: path,
                                     block: block, now: now ?? start)
    }

    private func reject(_ result: MobileAutoSetup.Route, line: UInt = #line) {
        guard case .notFound = result else { return XCTFail("must reject locally", line: line) }
    }

    func testMobileconfigOnlyForMatchedPersonalNetworkAndSingleDownload() throws {
        let config = try approve()
        let name = "Liuji.mobileconfig"
        reject(try route(config, name, token: "wrong"))
        reject(try route(config, name, headers: ["Host: unexpected"]))
        reject(try route(config, name, headers: ["Range: bytes=0-5"]))
        reject(try route(config, name, method: "POST"))
        reject(try route(config, name, now: start.addingTimeInterval(600)))
        guard case .download = try route(config, name, method: "HEAD"),
              case let .download(file) = try route(config, name) else { return XCTFail("no Wi-Fi payload") }
        XCTAssertEqual(file.contentType, "application/x-apple-aspen-config")
        let profile = try XCTUnwrap(PropertyListSerialization.propertyList(from: file.data, format: nil) as? [String: Any])
        let payload = try XCTUnwrap((profile["PayloadContent"] as? [[String: Any]])?.first)
        XCTAssertEqual(payload["ProxyServerPort"] as? Int, Int(port))
        XCTAssertTrue(payload["ProxyPassword"] as? String == config.password)
        XCTAssertEqual(payload["SSID_STR"] as? String, "自测网络")
        reject(try route(config, name))
        reject(try route(config, "android"))
        let manual = try MobileProxyConfiguration(interface: wifi, clientAddress: phone)
        reject(try route(manual, name, token: config.setup?.token))
    }

    func testEnterpriseWiFiIsNeverReplacedAndOptionalClientIsLimitedToWebPorts() throws {
        let config = try approve(enterprise: true)
        reject(try route(config, "Liuji.mobileconfig"))
        guard case let .download(file) = try route(config, "Liuji.conf") else { return XCTFail("no client profile") }
        let profile = String(decoding: file.data, as: UTF8.self)
        XCTAssertTrue(profile.contains("http, \(config.listenAddress), \(port), \(config.username), \(config.password)"))
        XCTAssertTrue(profile.contains("DEST-PORT,80,Liuji"))
        XCTAssertTrue(profile.contains("DEST-PORT,443,Liuji"))
        XCTAssertTrue(profile.contains("FINAL,DIRECT"))
        XCTAssertFalse(profile.contains("自测网络"))
        reject(try route(config, "Liuji.conf"))
    }

    func testAbsoluteTargetMustMatchLocalSetupEndpointAndCannotReplay() throws {
        let config = try approve(android: true)
        let origin = "http://\(wifi.address):\(port)"
        for wrong in [origin + "0", origin + "@another.invalid", "https://\(wifi.address):\(port)",
                      "http://\(phone):\(port)", origin + "/extra"] {
            reject(try route(config, "android", origin: wrong))
        }
        reject(try route(config, "android", headers: ["Host: other"], origin: origin))
        reject(try route(config, "android", token: "wrong", origin: origin))
        guard case .download = try route(config, "android", origin: origin) else {
            return XCTFail("expected approved local Android grant")
        }
        reject(try route(config, "android"))
    }

    func testAndroidRedemptionAndAuthenticatedHealthCheck() throws {
        let config = try approve(android: true)
        let other = try approve(android: true)
        reject(try route(config, "android", token: other.setup?.token))
        reject(try route(config, "android", method: "HEAD"))
        reject(try route(config, "Liuji.mobileconfig"))
        guard case let .download(file) = try route(config, "android") else { return XCTFail("no pairing payload") }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: file.data) as? [String: Any])
        XCTAssertEqual(json["code"] as? String, config.setup?.code)
        XCTAssertEqual(json["host"] as? String, config.listenAddress)
        XCTAssertEqual(json["port"] as? Int, Int(port))
        XCTAssertTrue(json["password"] as? String == config.password)
        reject(try route(config, "android"))
        reject(try route(config, "status", method: "HEAD"))
        let auth = "Proxy-Authorization: Basic " + Data("\(config.username):\(config.password)".utf8).base64EncodedString()
        reject(try route(other, "status", method: "HEAD", headers: [auth]))
        reject(try route(config, "status", method: "HEAD", headers: [auth, auth]))
        guard case .healthy = try route(config, "status", method: "HEAD", headers: [auth],
                                        now: start.addingTimeInterval(601)) else { return XCTFail("health check failed") }
    }
}
