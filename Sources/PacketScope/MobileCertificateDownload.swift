import CryptoKit
import Foundation
import Security

/// A link belongs to one paired phone and the currently running mobile listener.
struct MobileCertificateDownload: Sendable {
    let iosURL: URL
    let androidURL: URL
    let expiresAt: Date
    private let pairingID: UUID
    private let profile: Data
    private let certificate: Data
    private static let pathPrefix = "/.well-known/liuji-ca/"

    init(configuration: MobileProxyConfiguration, port: UInt16, certificateDER: Data, now: Date = Date()) throws {
        guard port > 0, let root = SecCertificateCreateWithData(nil, certificateDER as CFData),
              SecCertificateCopyData(root) as Data == certificateDER else {
            throw OwnedHTTPSError("无法从当前根证书创建手机下载链接。")
        }
        let address = "http://\(configuration.listenAddress):\(port)"
        let directory = address + Self.pathPrefix + UUID().uuidString.lowercased() + "/"
        guard let iosURL = URL(string: directory + "Liuji-CA.mobileconfig"),
              let androidURL = URL(string: directory + "Liuji-CA.crt") else {
            throw OwnedHTTPSError("手机代理地址无效，请重新开启手机代理。")
        }
        self.iosURL = iosURL
        self.androidURL = androidURL
        self.expiresAt = now.addingTimeInterval(600)
        self.pairingID = configuration.id
        self.certificate = certificateDER
        self.profile = try Self.makeProfile(certificateDER)
    }

    private static func makeProfile(_ certificate: Data) throws -> Data {
        // Give repeated installs of the same CA a stable profile identifier.
        let fingerprint = SHA256.hash(data: certificate).map { String(format: "%02x", $0) }.joined()
        let identifier = "local.packetscope.mac.ca." + fingerprint
        let payload: [String: Any] = [
            "PayloadType": "com.apple.security.root",
            "PayloadVersion": 1,
            "PayloadIdentifier": identifier + ".root",
            "PayloadUUID": UUID().uuidString,
            "PayloadDisplayName": "流迹 HTTPS 调试根证书",
            "PayloadCertificateFileName": "Liuji-CA.crt",
            "PayloadContent": certificate
        ]
        let profile: [String: Any] = [
            "PayloadType": "Configuration",
            "PayloadVersion": 1,
            "PayloadIdentifier": identifier,
            "PayloadUUID": UUID().uuidString,
            "PayloadDisplayName": "流迹 HTTPS 调试",
            "PayloadDescription": "用于调试自有 HTTPS 服务。安装前请核对 Mac 上显示的证书指纹。",
            "PayloadContent": [payload]
        ]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }

    struct File {
        let contentType: String
        let name: String
        let data: Data
    }

    enum Route {
        case proxy
        case healthy
        case notFound
        case download(File)
    }

    static func route(current: Self?, configuration: MobileProxyConfiguration, port: UInt16,
                      method: String, target: String, hosts: [String], now: Date = Date()) -> Route {
        let authority = "\(configuration.listenAddress):\(port)"
        // A browser may connect directly or use this listener as its HTTP proxy.
        // Keep stale links local even when no download is active.
        guard target.contains(pathPrefix) || hosts.contains(authority) || target == authority ||
                target.hasPrefix("http://\(authority)/") else { return .proxy }
        guard let current, current.pairingID == configuration.id, current.iosURL.port == Int(port),
              now < current.expiresAt, hosts == [authority], method == "GET" || method == "HEAD" else {
            return .notFound
        }
        if target == current.iosURL.path || target == current.iosURL.absoluteString {
            return .download(File(contentType: "application/x-apple-aspen-config",
                                  name: current.iosURL.lastPathComponent, data: current.profile))
        }
        if target == current.androidURL.path || target == current.androidURL.absoluteString {
            return .download(File(contentType: "application/x-x509-ca-cert",
                                  name: current.androidURL.lastPathComponent, data: current.certificate))
        }
        return .notFound
    }
}
