import SwiftUI

struct MobileCertificatePane: View {
    @ObservedObject var store: CaptureStore
    @State private var isAndroid = false
    @State private var refresh = 0
    @State private var loading = false
    @State private var error: String?
    @State private var copiedURL: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(WorkspaceTheme.failure)
                    .fixedSize(horizontal: false, vertical: true)
                Button("重试") { refresh += 1 }
            } else if let download = store.mobileCertificateDownload, let authority = store.mobileAuthority {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let remaining = max(0, Int(ceil(download.expiresAt.timeIntervalSince(context.date))))
                    HStack(alignment: .top, spacing: 18) {
                        code(download, seconds: remaining)
                        instructions
                    }
                }
                certificateInfo(authority)
                if #available(macOS 15, *) {
                    Toggle("已在手机上信任此证书，用于调试自有 HTTPS 服务", isOn: Binding(
                        get: { store.usesMobileCertificate }, set: store.setMobileCertificateEnabled
                    ))
                    .toggleStyle(.checkbox)
                    HStack {
                        Text(serviceStatus)
                            .foregroundStyle(WorkspaceTheme.muted)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        Button("配置自有服务…") { store.openHTTPS() }
                            .controlSize(.small)
                    }
                } else {
                    Text("使用服务端身份调试 HTTPS 需要 macOS 15 或更高版本。")
                        .foregroundStyle(WorkspaceTheme.muted)
                }
            } else {
                ProgressView("正在从 Mac 钥匙串准备流迹证书…")
                    .frame(maxWidth: .infinity, minHeight: 200)
            }
        }
        .font(.system(size: 12))
        .task(id: refresh) {
            loading = true
            error = nil
            copiedURL = nil
            defer { loading = false }
            do { try await store.prepareMobileCertificate(refresh: refresh != 0) }
            catch is CancellationError { return }
            catch { self.error = error.localizedDescription }
        }
    }

    private var serviceStatus: String {
        let settings = store.ownedHTTPS
        let identities = settings.routes.filter { !$0.requiresMobileAuthority }
        if identities.isEmpty { return "请添加自有服务的主机、端口和服务端身份文件。" }
        if !settings.enabled { return "HTTPS 调试已暂停，可在服务设置中恢复。" }
        return "已配置 \(identities.count) 个服务。更改将在手机下次连接时生效。"
    }

    private func code(_ download: MobileCertificateDownload, seconds: Int) -> some View {
        let url = isAndroid ? download.androidURL : download.iosURL
        return VStack(spacing: 7) {
            if seconds == 0 {
                Label("二维码已过期", systemImage: "clock.badge.exclamationmark")
                    .frame(width: 172, height: 172)
                    .background(WorkspaceTheme.sidebar)
            } else {
                MobileQRCode(url: url, label: "手机安装证书二维码，可用手机相机扫描或复制下载链接")
                    .overlay(Rectangle().strokeBorder(WorkspaceTheme.rule))
            }
            HStack(spacing: 12) {
                if seconds > 0 {
                    Text(String(format: "%02d:%02d 后失效", seconds / 60, seconds % 60))
                        .monospacedDigit()
                        .foregroundStyle(WorkspaceTheme.muted)
                }
                Button(seconds == 0 ? "重新生成二维码" : "刷新") { refresh += 1 }
                    .disabled(loading)
                    .buttonStyle(.link)
            }
            Button {
                CopyText.toPasteboard(url.absoluteString)
                copiedURL = url
            } label: {
                Label(copiedURL == url ? "已复制" : "复制下载链接", systemImage: copiedURL == url ? "checkmark" : "link")
            }
            .disabled(seconds == 0 || loading)
            .buttonStyle(.borderless)
        }
        .frame(width: 172)
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 11) {
            Picker("手机系统", selection: $isAndroid) {
                Text("iPhone / iPad").tag(false)
                Text("Android").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            if isAndroid {
                step(1, "用手机扫码，在浏览器中下载 Liuji-CA.crt。")
                step(2, "在系统设置中搜索「安装证书」，选择「CA 证书」，打开下载的文件。")
                step(3, "核对证书名称和指纹，按系统提示确认安装。")
                Text("应用需允许使用用户安装的 CA。").foregroundStyle(WorkspaceTheme.muted)
            } else {
                step(1, "用相机扫码，在 Safari 中允许下载描述文件。")
                step(2, "打开「设置 → 已下载描述文件」，核对证书后点「安装」。")
                step(3, "前往「设置 → 通用 → 关于本机 → 证书信任设置」，为下方证书开启完全信任。")
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func step(_ index: Int, _ title: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Text(String(index))
                .font(.system(size: 11, weight: .semibold))
                .frame(width: 18, height: 18)
                .foregroundStyle(WorkspaceTheme.accent)
                .background(WorkspaceTheme.accentFill, in: Circle())
            Text(title).lineSpacing(2)
        }
    }

    private func certificateInfo(_ authority: MobileCertificateAuthority) -> some View {
        let bytes = authority.fingerprint.split(separator: ":")
        let rows = [bytes.prefix(16), bytes.suffix(16)].map { $0.joined(separator: ":") }
        return VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text(authority.name).fontWeight(.semibold)
                Spacer()
                Button("复制 SHA-256 指纹") { CopyText.toPasteboard(authority.fingerprint) }
                    .buttonStyle(.link)
            }
            Text(rows.joined(separator: "\n"))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(WorkspaceTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        .padding(12)
        .background(WorkspaceTheme.sidebar, in: RoundedRectangle(cornerRadius: 9))
    }
}
