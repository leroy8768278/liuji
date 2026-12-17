import Foundation
import XCTest
@testable import PacketScope

final class MobileWiFiProfileTests: XCTestCase {
    private func pair() throws -> MobileProxyConfiguration {
        let wifi = MobileProxyInterface(name: "fixture", address: "192.168.55.10", prefixLength: 24)
        return try MobileProxyConfiguration(interface: wifi, clientAddress: "192.168.55.20")
    }

    private func decode(_ data: Data) throws -> (profile: [String: Any], wifi: [String: Any]) {
        var format = PropertyListSerialization.PropertyListFormat.binary
        let object = try PropertyListSerialization.propertyList(from: data, options: [], format: &format)
        XCTAssertEqual(format, .xml)
        let profile = try XCTUnwrap(object as? [String: Any])
        let payloads = try XCTUnwrap(profile["PayloadContent"] as? [[String: Any]])
        XCTAssertEqual(payloads.count, 1)
        return (profile, try XCTUnwrap(payloads.first))
    }

    func testOnlyWiFiProxyIsConfiguredAndRemovable() throws {
        let configuration = try pair()
        let ssid = " 工作区 <A&B> "
        for encryption in ["WPA", "WPA2", "WPA3", "None"] {
            let settings = try MobileWiFiProfile(ssid: ssid, encryption: encryption)
            let (profile, wifi) = try decode(settings.data(configuration: configuration, port: 51888))
            XCTAssertEqual(profile["PayloadType"] as? String, "Configuration")
            XCTAssertEqual(profile["TargetDeviceType"] as? Int, 1)
            XCTAssertEqual(profile["DurationUntilRemoval"] as? Double, 7_200)
            XCTAssertNotEqual(profile["PayloadRemovalDisallowed"] as? Bool, true)
            let description = try XCTUnwrap(profile["PayloadDescription"] as? String)
            XCTAssertTrue(description.contains(ssid))
            XCTAssertTrue(description.contains("2 小时"))
            XCTAssertTrue(description.contains("VPN 与设备管理"))
            XCTAssertFalse(description.contains(configuration.password))
            XCTAssertEqual(wifi["PayloadType"] as? String, "com.apple.wifi.managed")
            XCTAssertEqual(wifi["SSID_STR"] as? String, ssid)
            XCTAssertEqual(wifi["EncryptionType"] as? String, encryption)
            XCTAssertNil(wifi["Password"])
            XCTAssertNil(wifi["EAPClientConfiguration"])
            XCTAssertNil(wifi["PayloadCertificateUUID"])
            XCTAssertEqual(wifi["ProxyType"] as? String, "Manual")
            XCTAssertEqual(wifi["ProxyServer"] as? String, configuration.listenAddress)
            XCTAssertEqual(wifi["ProxyServerPort"] as? Int, 51888)
            XCTAssertEqual(wifi["ProxyUsername"] as? String, configuration.username)
            XCTAssertTrue(wifi["ProxyPassword"] as? String == configuration.password)
        }
    }

    func testReinstallReusesIdentifiersAndUpdatesCredentials() throws {
        let settings = try MobileWiFiProfile(ssid: "Lab", encryption: "WPA2")
        let first = try decode(settings.data(configuration: pair(), port: 51888))
        let second = try decode(settings.data(configuration: pair(), port: 51999))
        for (old, new) in [(first.profile, second.profile), (first.wifi, second.wifi)] {
            let identifier = try XCTUnwrap(old["PayloadIdentifier"] as? String)
            XCTAssertEqual(new["PayloadIdentifier"] as? String, identifier)
            XCTAssertNotEqual(old["PayloadUUID"] as? String, new["PayloadUUID"] as? String)
            XCTAssertEqual(new["PayloadVersion"] as? Int, 1)
        }
        XCTAssertEqual(second.wifi["ProxyServerPort"] as? Int, 51999)
        XCTAssertFalse(first.wifi["ProxyPassword"] as? String == second.wifi["ProxyPassword"] as? String)
    }

    func testValidatesSSIDBytesSecurityAndPort() throws {
        let limit = String(repeating: "网", count: 10) + "ab"
        let settings = try MobileWiFiProfile(ssid: limit, encryption: "WPA2")
        XCTAssertEqual(settings.ssid, limit)
        for ssid in ["", "　 ", "a\nb", "a\u{0}", "a\u{7F}", "a\u{FFFF}", limit + "c"] {
            XCTAssertThrowsError(try MobileWiFiProfile(ssid: ssid, encryption: "WPA2"))
        }
        for encryption in ["", "Any", "WEP", "WPA2-Enterprise", "802.1X", "none"] {
            XCTAssertThrowsError(try MobileWiFiProfile(ssid: "a", encryption: encryption))
        }
        let configuration = try pair()
        XCTAssertThrowsError(try settings.data(configuration: configuration, port: 0))
    }
}
