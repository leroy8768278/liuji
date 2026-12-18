import Foundation
import JavaScriptCore
import XCTest
@testable import PacketScope

final class MobilePairingPageTests: XCTestCase {
    private let token = String(repeating: "a", count: 32)
    private let suffix = "#Intent;scheme=liuji;package=local.packetscope.helper;end"

    func testIncompleteLinkAndUnsupportedBrowsersClearFragmentAndExplainRescanning() throws {
        let html = MobilePairingPage.html
        let start = try XCTUnwrap(html.range(of: "<script>")).upperBound
        let end = try XCTUnwrap(html.range(of: "</script>")).lowerBound
        let hash = "#aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa.testPrefix12"
        for (fragment, missing, title) in [("", "", "接入链接不完整"), ("#partial", "", "接入链接不完整"),
                                          (hash, "fetch", "当前浏览器不支持扫码接入"),
                                          (hash, "AbortController", "当前浏览器不支持扫码接入")] {
            let context = try XCTUnwrap(JSContext())
            let result = context.evaluateScript("""
            const location = { hash: '\(fragment)' };
            const history = { replaceState(a, b, path) { location.hash = ''; location.path = path; } };
            const navigator = { userAgent: 'Android UCBrowser' };
            const nodes = { code: {}, title: {}, hint: {} };
            const document = { getElementById: id => nodes[id] };
            let attempts = 0;
            const fetch = '\(missing)' === 'fetch' ? undefined : () => attempts++;
            const AbortController = '\(missing)' === 'AbortController' ? undefined : class { constructor() { attempts++; } };
            \(html[start..<end])
            location.hash === '' && location.path === '/pair' && attempts === 0 &&
              nodes.title.textContent === '\(title)' && nodes.hint.textContent.includes('Chrome') &&
              nodes.hint.textContent.includes('重新扫码接入');
            """)
            XCTAssertNil(context.exception)
            XCTAssertTrue(try XCTUnwrap(result).toBool(), title + missing)
        }
    }

    private func intent(host: String = "172.20.4.10", phone: Any? = nil) throws -> String? {
        var data: [String: Any] = [
            "host": host, "port": 51234, "setupToken": token, "username": "liuji",
            "passwordSuffix": "testSuffix12", "ssid": "", "enterprise": false,
            "hasAPK": true, "expires": 1_800_000_000
        ]
        data["pinnedClient"] = phone
        let json = String(decoding: try JSONSerialization.data(withJSONObject: data), as: UTF8.self)
        let context = try XCTUnwrap(JSContext())
        let result = context.evaluateScript("""
        const data = \(json);
        const location = { hostname: data.host };
        \(MobilePairingPage.setupScript)
        validSetup(data) ? androidIntent(data) : null;
        """)
        XCTAssertNil(context.exception)
        let value = try XCTUnwrap(result)
        return value.isNull ? nil : value.toString()
    }

    func testOnlyExplicitPinsAppendPhoneAddressAndNeverCredentials() throws {
        let base = "intent://connect/172.20.4.10/51234/\(token)"
        XCTAssertEqual(try intent(), base + suffix)
        XCTAssertEqual(try intent(phone: "172.20.8.11"), base + "/172.20.8.11" + suffix)
        XCTAssertNotNil(try intent(host: "10.1.2.3", phone: "10.249.8.11"))
        XCTAssertNotNil(try intent(host: "192.168.1.10", phone: "192.168.8.11"))
        XCTAssertNotNil(try intent(phone: "172.20.5.0")) // Usable within a /22.
    }

    func testInvalidPinNeverFallsBackToAnUnrestrictedIntent() throws {
        let invalid: [Any] = [
            NSNull(), false, 123, ["172.20.8.11"], "", "172.20.4.10", "172.20.8", "172.20.8.256",
            "172.20.08.11", "172.20.8.11 ", "::ffff:172.20.8.11", "172.20.8.11/22", "172.20.8.11#Intent",
            "172.20.8.11;end", "172.20.8.11%2f", "127.0.0.1", "10.1.2.3", "192.168.1.2", "172.16.0.0",
            "172.31.255.255", "172.15.8.11", "172.32.8.11", "203.0.113.1"
        ]
        for phone in invalid {
            XCTAssertNil(try intent(phone: phone), String(describing: phone))
        }
    }
}
