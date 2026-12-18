import SwiftUI

struct MobileSetupOptionsView: View {
    @Binding var network: MobileWiFiOptions
    let android: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if android {
                Label("Android · 流迹助手", systemImage: "apps.iphone").fontWeight(.semibold)
                Text("在手机页面打开助手，核对地址和六位数字，授权临时 VPN。无需修改 Wi-Fi。")
            } else if network.enterprise {
                Label("企业 Wi-Fi · 保留现有认证", systemImage: "building.2").fontWeight(.semibold)
                Text("不会生成个人 Wi-Fi 描述文件。若网络允许使用 VPN，可从手机页面导入已安装的 Surge；也可以换用个人 Wi-Fi 后重新扫码。")
            } else {
                Label("iPhone / iPad · Wi-Fi 代理描述文件", systemImage: "wifi").fontWeight(.semibold)
                HStack {
                    TextField("Wi-Fi 名称", text: $network.ssid, prompt: Text("输入手机当前连接的 Wi-Fi 名称"))
                        .textFieldStyle(.roundedBorder).disableAutocorrection(true)
                    Picker("安全类型", selection: $network.encryption) {
                        Text("WPA2 个人").tag("WPA2")
                        Text("WPA3 个人").tag("WPA3")
                        Text("WPA 个人").tag("WPA")
                        Text("开放网络").tag("None")
                        Text("企业网络").tag("Enterprise")
                    }
                    .labelsHidden().frame(width: 130)
                }
                if network.encryption == "Enterprise" {
                    Text("保留企业认证，仅提供可选的 Surge 导入和手动接入。")
                } else if network.ssid.isEmpty {
                    Text("填写个人 Wi-Fi 的准确名称即可生成代理配置，无需输入密码。留空仅提供 Surge 导入和手动接入。")
                } else if let validationError {
                    Text(validationError).foregroundStyle(WorkspaceTheme.failure)
                } else {
                    Text("请确认上方网络名完全一致。手机用 Safari 下载并确认安装，仅用于个人网络。")
                }
            }
        }
        .font(.system(size: 12))
        .foregroundStyle(WorkspaceTheme.muted)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var validationError: String? {
        do { _ = try network.profile(); return nil } catch { return error.localizedDescription }
    }
}

struct MobileSetupStatusView: View {
    let setup: MobileAutoSetup
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Label("核对码 " + setup.code, systemImage: "checkmark.shield").fontWeight(.medium).monospacedDigit()
                Spacer()
                Text("自动配置入口有效至 " + setup.expires.formatted(date: .omitted, time: .standard))
                    .foregroundStyle(WorkspaceTheme.muted)
            }
            if setup.android {
                Text("请保留手机原配对页，在该页点「打开流迹助手」，核对数字后授权。若已刷新或关闭页面，请点「重新扫码接入」。")
                if let hash = MobileAutoSetup.apkHash {
                    DisclosureGroup("核对助手安装包 SHA-256") {
                        Text(hash.prefix(32) + "\n" + hash.suffix(32))
                            .font(.system(size: 11, design: .monospaced)).textSelection(.enabled)
                    }
                }
            } else if let profile = setup.profile {
                Text("在 Safari 下载「流迹 Wi-Fi 临时代理」，确认仅配置「\(profile.ssid)」后安装。调试结束请在手机的「VPN 与设备管理」移除此描述文件。")
            } else {
                Text("未更改手机 Wi-Fi。若已在手机上导入 Surge 配置，请核对并启动；调试结束后停用并恢复原配置。")
            }
            Text("手机页面入口失效后，请停止手机代理并重新扫码。").foregroundStyle(WorkspaceTheme.muted)
        }
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
