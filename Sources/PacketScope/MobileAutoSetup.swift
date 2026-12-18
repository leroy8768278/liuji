import CoreWLAN
import CryptoKit
import Foundation

/// Read only the name and security type of the selected adapter. macOS can
/// redact the name. Never request the network password or read the Keychain.
struct MobileWiFiOptions {
    var ssid = ""
    var encryption = "WPA2"
    var enterprise = false

    static func current(_ interface: String) -> Self {
        guard let wifi = CWWiFiClient.shared().interface(withName: interface) else { return Self() }
        var options = Self()
        switch wifi.security() {
        case .wpaEnterprise, .wpaEnterpriseMixed, .wpa2Enterprise, .wpa3Enterprise, .enterprise, .dynamicWEP:
            options.enterprise = true
            return options
        case .none: options.encryption = "None"
        case .wpa3Personal: options.encryption = "WPA3"
        case .wpaPersonal, .wpaPersonalMixed: options.encryption = "WPA"
        case .wpa2Personal, .wpa3Transition, .personal: break
        default: return options
        }
        if let name = wifi.ssid(), name != "<redacted>" { options.ssid = name }
        return options
    }

    func profile() throws -> MobileWiFiProfile? {
        guard !enterprise, !ssid.isEmpty else { return nil }
        return try MobileWiFiProfile(ssid: ssid, encryption: encryption)
    }
}

/// Created only by the approved QR workflow. The proxy listener has already
/// matched the socket's actual address to the paired phone. Nothing here is
/// forwarded or shown as a captured request.
final class MobileAutoSetup: @unchecked Sendable {
    static let root = "/.well-known/liuji-connect/"
    static let apkURL = Bundle.main.url(forResource: "Liuji-Android", withExtension: "apk")
    static let apk = apkURL.flatMap { try? Data(contentsOf: $0, options: .mappedIfSafe) }
    static let apkHash = apk.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() }

    let token = UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
    let code: String
    let expires: Date
    let profile: MobileWiFiProfile?
    let enterprise: Bool
    let android: Bool

    private let lock = NSLock()
    private var redeemed = false

    init(code: String, network: MobileWiFiOptions, android: Bool, now: Date) throws {
        self.code = code
        self.android = android
        self.enterprise = network.enterprise
        self.profile = android ? nil : try network.profile()
        expires = now.addingTimeInterval(600)
    }

    var browserFields: [String: Any] {
        ["code": code, "setupToken": token, "expires": Int(expires.timeIntervalSince1970),
         "ssid": profile?.ssid ?? "", "enterprise": enterprise, "hasAPK": Self.apk != nil]
    }

    typealias Route = MobileCertificateDownload.Route
    typealias File = MobileCertificateDownload.File

    static func route(configuration: MobileProxyConfiguration, port: UInt16,
                      method: String, target: String, block: HTTPHeaderBlock, now: Date = Date()) -> Route {
        let authority = "\(configuration.listenAddress):\(port)"
        guard port > 0,
              block.values("host") == [authority], block.values("range").isEmpty,
              method == "GET" || method == "HEAD" else { return .notFound }
        // Only strip an absolute URI prefix that matches this listener exactly.
        let origin = "http://\(authority)"
        let target = target.hasPrefix(origin + root) ? String(target.dropFirst(origin.count)) : target
        if target == root + "status" {
            return method == "HEAD" && configuration.authorizes(block.values("proxy-authorization")) ? .healthy : .notFound
        }
        guard let grant = configuration.setup else { return .notFound }
        let path = root + grant.token + "/"
        guard now < grant.expires, target.hasPrefix(path) else { return .notFound }
        let name = String(target.dropFirst(path.count))
        if name == "Liuji-Android.apk", let apk {
            return .download(File(contentType: "application/vnd.android.package-archive", name: name, data: apk))
        }
        // A preview HEAD must not consume the phone's grant. GET hands out
        // credentials exactly once, even across simultaneous connections.
        return grant.lock.withLock {
            guard !grant.redeemed else { return .notFound }
            let file: File
            switch name {
            case "Liuji.mobileconfig":
                guard let profile = grant.profile,
                      let data = try? profile.data(configuration: configuration, port: port) else { return .notFound }
                file = File(contentType: "application/x-apple-aspen-config", name: name, data: data)
            case "android":
                guard method == "GET", let data = try? JSONSerialization.data(withJSONObject: [
                    "host": configuration.listenAddress, "port": Int(port), "code": grant.code,
                    "username": configuration.username, "password": configuration.password
                ]) else { return .notFound }
                file = File(contentType: "application/json", name: "pairing.json", data: data)
            case "Liuji.conf":
                // Optional iOS client for networks where replacing a Wi-Fi
                // payload would interfere with enterprise authentication.
                let text = """
                [General]

                [Proxy]
                Liuji = http, \(configuration.listenAddress), \(port), \(configuration.username), \(configuration.password)

                [Rule]
                IP-CIDR,\(configuration.listenAddress)/32,DIRECT,no-resolve
                DEST-PORT,80,Liuji
                DEST-PORT,443,Liuji
                FINAL,DIRECT

                """
                file = File(contentType: "text/plain; charset=utf-8", name: name, data: Data(text.utf8))
            default: return .notFound
            }
            if method == "GET" { grant.redeemed = true }
            return .download(file)
        }
    }
}
