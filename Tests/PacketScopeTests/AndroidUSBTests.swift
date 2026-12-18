import Foundation
import XCTest
@testable import PacketScope

final class AndroidUSBTests: XCTestCase {
    func testOneAuthorizedUSBTransportOnly() throws {
        let usb = "fixture device usb:0-1 product:pixel model:Pixel transport_id:42"
        let wifi = "192.168.1.100:5555 device product:pixel model:Pixel transport_id:21"
        let found = try AndroidUSBDevice.identify("List of devices attached\n" + wifi + "\n" + usb)
        XCTAssertEqual(found.transport, "42")
        XCTAssertEqual(found.fingerprint.count, 64)
        XCTAssertNotEqual(found.fingerprint, try AndroidUSBDevice.identify("other device usb:1-1 transport_id:42").fingerprint)
        for listing in [wifi, "", usb + "\nsecond device usb:1-4 transport_id:22",
                        "a unauthorized usb:0-2 transport_id:55", "a offline usb:1-2 transport_id:99",
                        "a device usb:1-2 transport_id:0", "a device usb:1-2 transport_id:none"] {
            XCTAssertThrowsError(try AndroidUSBDevice.identify(listing))
        }
    }

    func testRecoveryOnlyAcceptsValidatedEmptyOriginalProxy() throws {
        for original in ["null", ":0"] {
            let record = try XCTUnwrap(AndroidUSBRecovery(message: "PREPARE 31234 " + original, device: "test"))
            XCTAssertEqual(record.original, original)
            XCTAssertEqual(record.port, 31234)
            XCTAssertEqual(record, try JSONDecoder().decode(AndroidUSBRecovery.self, from: JSONEncoder().encode(record)))
        }
        for bad in ["READY 1234", "PREPARE 0 null", "PREPARE 65536 :0", "PREPARE 9100 existing",
                    "PREPARE 5555 null extra", "PREPARE 1000 :0;suffix"] {
            XCTAssertNil(AndroidUSBRecovery(message: bad, device: "test"))
        }
    }

    func testUSBProbeUsesCredentialsWithoutIssuingAnAutomaticSetupGrant() throws {
        let wifi = MobileProxyInterface(name: "fixture", address: "172.19.12.34", prefixLength: 22)
        let peer = "172.19.24.10"
        let config = try MobileProxyConfiguration(interface: wifi, clientAddress: peer, restrictedTo: peer)
        XCTAssertNil(config.setup)
        func route(_ name: String, _ auth: Bool) throws -> MobileAutoSetup.Route {
            let path = MobileAutoSetup.root + name
            let header = "Proxy-Authorization: Basic " + Data("liuji:\(config.password)".utf8).base64EncodedString()
            var fields = ["HEAD \(path) HTTP/1.1", "Host: \(wifi.address):52100"]
            if auth { fields.append(header) }
            let block = try HTTPHeaderBlock(Data(fields.joined(separator: "\r\n").utf8))
            return MobileAutoSetup.route(configuration: config, port: 52100, method: "HEAD", target: path, block: block)
        }
        guard case .healthy = try route("status", true),
              case .notFound = try route("status", false),
              case .notFound = try route("dummy/android", true) else { return XCTFail("bad USB scope") }
    }
}
