import Foundation

/// A removable, per-network iOS profile. The phone handles Wi-Fi authentication.
struct MobileWiFiProfile: Sendable {
    let ssid: String
    let encryption: String

    init(ssid: String, encryption: String) throws {
        guard (1...32).contains(ssid.utf8.count),
              !ssid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              ssid.rangeOfCharacter(from: .controlCharacters) == nil,
              !ssid.contains("\u{FFFE}"), !ssid.contains("\u{FFFF}") else {
            throw ProfileError.invalidSSID
        }
        guard ["WPA2", "WPA3", "WPA", "None"].contains(encryption) else {
            throw ProfileError.unsupportedEncryption
        }
        self.ssid = ssid
        self.encryption = encryption
    }

    func data(configuration: MobileProxyConfiguration, port: UInt16) throws -> Data {
        guard port > 0 else { throw ProfileError.invalidPort }
        // Stable identifiers let a later pairing replace a stale proxy rather than
        // accumulating profiles. UUIDs identify this specific installation.
        let identifier = "local.packetscope.mac.mobile-proxy"
        let wifi: [String: Any] = [
            "PayloadType": "com.apple.wifi.managed",
            "PayloadVersion": 1,
            "PayloadIdentifier": identifier + ".wifi",
            "PayloadUUID": UUID().uuidString,
            "PayloadDisplayName": "流迹 · \(ssid)",
            "SSID_STR": ssid,
            "EncryptionType": encryption,
            "ProxyType": "Manual",
            "ProxyServer": configuration.listenAddress,
            "ProxyServerPort": Int(port),
            "ProxyUsername": configuration.username,
            "ProxyPassword": configuration.password
        ]
        let description = """
        仅在 Wi-Fi「\(ssid)」上，使用系统代理的应用会通过 \(configuration.listenAddress):\(port) 转发请求，供流迹临时调试。
        已设为安装 2 小时后自动移除。若提前结束或到时仍未移除，请前往「设置 → 通用 → VPN 与设备管理」手动移除此描述文件，以免影响上网。
        """
        let profile: [String: Any] = [
            "PayloadType": "Configuration",
            "PayloadVersion": 1,
            "PayloadIdentifier": identifier,
            "PayloadUUID": UUID().uuidString,
            "PayloadDisplayName": "流迹 Wi-Fi 临时代理",
            "PayloadDescription": description,
            "TargetDeviceType": 1,
            "DurationUntilRemoval": 7_200.0,
            "PayloadContent": [wifi]
        ]
        return try PropertyListSerialization.data(fromPropertyList: profile, format: .xml, options: 0)
    }

    private enum ProfileError: LocalizedError {
        case invalidSSID, unsupportedEncryption, invalidPort

        var errorDescription: String? {
            switch self {
            case .invalidSSID: "请填写 Wi-Fi 名称（1 至 32 个 UTF-8 字节，不能全为空白或包含控制字符）。"
            case .unsupportedEncryption: "仅支持 WPA、WPA2、WPA3 个人网络或开放网络。"
            case .invalidPort: "手机代理端口无效，请重新开启手机代理。"
            }
        }
    }
}
