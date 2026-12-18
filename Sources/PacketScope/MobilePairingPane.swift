import SwiftUI

struct MobilePairingPane: View {
    @ObservedObject var pairing: MobilePairingController
    let hasInterface: Bool
    let refresh: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !hasInterface {
                Label("请连接 Wi-Fi，再刷新网卡。", systemImage: "wifi.slash")
                    .foregroundStyle(WorkspaceTheme.warning)
            } else if let session = pairing.session {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let remaining = max(0, Int(ceil(session.expiresAt.timeIntervalSince(context.date))))
                    if remaining == 0 {
                        Label("接入码已过期，请重新生成。", systemImage: "clock")
                    } else if let peer = session.clientAddress {
                        confirmation(peer, code: session.code, routed: session.isCrossSubnet, remaining: remaining)
                    } else {
                        scanning(session, remaining: remaining)
                    }
                }
            } else if pairing.preparing {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在生成接入码…")
                }
            } else {
                HStack(spacing: 16) {
                    Image(systemName: "qrcode.viewfinder")
                        .font(.system(size: 38, weight: .light))
                        .foregroundStyle(WorkspaceTheme.accent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("扫码自动配置代理").font(.system(size: 14, weight: .semibold))
                        Text("iPhone 用 Safari 安装个人 Wi-Fi 描述文件，Android 用流迹助手授权临时 VPN。无需手填代理地址或密码。")
                            .foregroundStyle(WorkspaceTheme.muted)
                    }
                }
                if let error = pairing.error {
                    Label(error, systemImage: "exclamationmark.circle").foregroundStyle(WorkspaceTheme.failure)
                }
            }
        }
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func scanning(_ session: MobilePairingSession, remaining: Int) -> some View {
        HStack(spacing: 22) {
            VStack(spacing: 6) {
                MobileQRCode(url: session.url, label: "手机接入二维码，请使用手机相机扫描")
                    .overlay(Rectangle().strokeBorder(WorkspaceTheme.rule))
                HStack(spacing: 14) {
                    countdown(remaining)
                    Button("刷新", action: refresh).buttonStyle(.link)
                }
            }
            VStack(alignment: .leading, spacing: 12) {
                if session.pageRequested {
                    Text("已收到页面请求").font(.system(size: 16, weight: .semibold))
                    Text("等待浏览器提交配对请求。若没有出现六位数字，请用手机相机重新扫码，在 Chrome 或 Safari 中打开完整链接。")
                } else if pairing.rejectedPeer {
                    Text("已拒绝不符合要求的连接").font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(WorkspaceTheme.warning)
                    if let address = session.restrictedTo {
                        Text("仅允许 \(address) 接入。请核对手机当前 Wi-Fi 的 IPv4 地址。如有变化，请更新地址后重新生成接入码。")
                    } else {
                        Text("请确认设备在同一私有地址段内，且 Wi-Fi 允许设备互访。")
                    }
                } else {
                    Text("等待手机扫码").font(.system(size: 16, weight: .semibold))
                    Text("用手机相机扫码，Android 用 Chrome 打开，iPhone 用 Safari 打开。跨子网也只需扫一次，核对六位数字后在 Mac 上确认。")
                }
                Text("扫码无需填端口。若为流迹手动设置过 Wi-Fi 代理，请先恢复原设置（原来未使用代理就选「无」）。")
                    .foregroundStyle(WorkspaceTheme.muted)
            }
            .lineSpacing(2)
        }
    }

    private func confirmation(_ peer: String, code: String, routed: Bool, remaining: Int) -> some View {
        VStack(spacing: 10) {
            Label("手机 \(peer) 请求接入", systemImage: "iphone")
                .font(.system(size: 14, weight: .medium))
            Text(code)
                .font(.system(size: 32, weight: .semibold, design: .monospaced))
                .tracking(5)
                .foregroundStyle(WorkspaceTheme.accent)
                .accessibilityLabel("核对码 " + code.map(String.init).joined(separator: " "))
            if pairing.approved {
                ProgressView("正在开启代理…").controlSize(.small)
            } else {
                Text(routed ? "跨子网接入。请核对手机 IP 和六位数字，确认后仅允许这台手机使用本次代理。" :
                     "核对码与手机页面一致后再确认。确认将开启本机监听和手机代理。")
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                countdown(remaining)
            }
        }
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
        .background(WorkspaceTheme.accentFill, in: RoundedRectangle(cornerRadius: 10))
    }

    private func countdown(_ seconds: Int) -> some View {
        Text(String(format: "%02d:%02d 后失效", seconds / 60, seconds % 60))
            .monospacedDigit()
            .foregroundStyle(WorkspaceTheme.muted)
    }
}
