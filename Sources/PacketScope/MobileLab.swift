import Foundation

/// The listener is bound to one private interface. Only the TCP peer address
/// grants access. Client-provided HTTP headers never identify a device.
struct MobileLabAccess: Sendable {
    struct Entry: Sendable {
        let device: CapturePhoneDevice
        let configuration: MobileProxyConfiguration
    }

    let interface: MobileProxyInterface
    private(set) var peers: [String: Entry] = [:]

    init(interface: MobileProxyInterface, devices: [CapturePhoneDevice]) throws {
        self.interface = interface
        for device in devices {
            let configuration = try MobileProxyConfiguration(interface: interface, clientAddress: device.address,
                                                            restrictedTo: device.address)
            guard peers[device.address] == nil else { throw OwnedHTTPSError("手机 IP 地址重复。") }
            peers[device.address] = Entry(device: device, configuration: configuration)
        }
    }

    static func registered(_ devices: [CapturePhoneDevice], name: String, address: String,
                           on interface: MobileProxyInterface) throws -> [CapturePhoneDevice] {
        let ip = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if let error = interface.validateClientAddress(ip, restrictedTo: ip) { throw OwnedHTTPSError(error) }
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard label.count <= 32, label.rangeOfCharacter(from: .controlCharacters) == nil else {
            throw OwnedHTTPSError("设备名称须为单行，最长 32 个字符。")
        }
        var updated = devices
        let existing = updated.firstIndex { $0.address == ip }
        let device = CapturePhoneDevice(id: existing.map { devices[$0].id } ?? UUID().uuidString,
                                        name: label.isEmpty ? ip : label, address: ip)
        if let existing { updated[existing] = device } else { updated.append(device) }
        return updated
    }
}

/// Stores public artifacts only. The signing key never enters the download path.
struct MobileLabPortal: Sendable {
    private let files: [String: MobileCertificateDownload.File]

    init(authority: MobileCertificateAuthority) throws {
        let der = authority.certificateDER
        let base64 = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        let pem = "-----BEGIN CERTIFICATE-----\n\(base64)\n-----END CERTIFICATE-----\n"
        let page = """
        <!doctype html><html lang="zh-CN"><meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>流迹 · 测试证书</title>
        <style>body{font:16px/1.6 system-ui;max-width:32em;margin:36px auto;padding:0 22px;color:#182c32}
        a{display:block;background:#096958;border-radius:12px;color:white;padding:12px 18px;text-decoration:none;font-weight:600}
        code{display:block;overflow-wrap:anywhere;background:#ecf6f4;padding:14px;border-radius:12px}p{margin:8px 0 22px}</style>
        <h1>安装流迹测试证书</h1><p>仅用于授权测试。安装前请与 Mac 上的 SHA-256 指纹逐项核对。</p>
        <strong>\(authority.name)</strong><code>\(authority.fingerprint)</code><br>
        <a href="/ca/ios">iPhone / iPad · 下载描述文件</a>
        <p>使用 Safari 下载，在设置中安装，再到「通用 → 关于本机 → 证书信任设置」开启完全信任。</p>
        <a href="/ca/android">Android · 下载 CRT 证书</a><p>在设置中搜索「安装证书」，选择「CA 证书」。</p>
        <a href="/ca/harmony">鸿蒙 · 下载 PEM 证书</a><p>在「证书与凭据」中从存储设备安装 CA 证书。</p>
        <p>完成测试请恢复 Wi-Fi 代理，移除不再使用的测试证书。</p></html>
        """
        files = [
            "/ca": .init(contentType: "text/html; charset=utf-8", name: "index.html", data: Data(page.utf8)),
            "/ca/ios": .init(contentType: "application/x-apple-aspen-config", name: "Liuji-CA.mobileconfig",
                             data: try MobileCertificateDownload.makeProfile(der)),
            "/ca/android": .init(contentType: "application/x-x509-ca-cert", name: "Liuji-CA.crt", data: der),
            "/ca/harmony": .init(contentType: "application/x-pem-file", name: "Liuji-CA.pem", data: Data(pem.utf8))
        ]
    }

    static func route(current: Self?, host: String, port: UInt16, method: String, target: String,
                      hosts: [String]) -> MobileCertificateDownload.Route {
        let authority = "\(host):\(port)"
        let base = "http://\(authority)"
        guard hosts.contains(authority) || target == authority || target.hasPrefix(base + "/") else { return .proxy }
        guard hosts == [authority], method == "GET" || method == "HEAD" else { return .notFound }
        let path = target.hasPrefix(base + "/") ? String(target.dropFirst(base.count)) : target
        let key = ["/ca/", "/"].contains(path) ? "/ca" : path
        guard let file = current?.files[key] else { return .notFound }
        return .download(file)
    }
}
