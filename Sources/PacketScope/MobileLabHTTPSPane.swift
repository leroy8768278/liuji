import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct MobileLabHTTPSPane: View {
    @ObservedObject var store: CaptureStore
    @ObservedObject var settings: OwnedHTTPSSettings
    let downloadURL: String
    @State private var loading = true
    @State private var retry = 0
    @State private var certificateError: String?
    @State private var actionError: String?
    @State private var copied = false
    @State private var platform = Platform.iOS
    @State private var host = ""
    @State private var port = "443"

    private enum Platform: String, CaseIterable {
        case iOS = "iOS"
        case android = "Android"
        case harmony = "鸿蒙"

        var instruction: String {
            switch self {
            case .iOS:
                "用 Safari 下载并安装描述文件。在「设置 → 通用 → 关于本机 → 证书信任设置」对流迹证书开启完全信任。"
            case .android:
                "下载 CRT 文件，在系统设置中搜索「安装证书」，选择「CA 证书」并安装。测试应用也需信任此 CA。"
            case .harmony:
                "下载 PEM 文件，在「设置 → 隐私和安全 → 高级 → 证书与凭据」中选择安装 CA 证书。测试应用也需信任此 CA。"
            }
        }
    }

    private var routes: [OwnedHTTPSRoute] { settings.routes.filter(\.requiresMobileAuthority) }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            if loading {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("正在从 Mac 钥匙串准备调试证书…")
                }
                .frame(maxWidth: .infinity, minHeight: 180)
            } else if let authority = store.mobileAuthority, certificateError == nil {
                certificate(authority)
                domains
                if let actionError {
                    Label(actionError, systemImage: "exclamationmark.circle")
                        .foregroundStyle(WorkspaceTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Label(certificateError ?? "未能准备证书，请重试。", systemImage: "exclamationmark.circle")
                    .foregroundStyle(WorkspaceTheme.failure)
                    .fixedSize(horizontal: false, vertical: true)
                Button("重试") { retry += 1 }
            }
        }
        .task(id: retry) {
            if let seed = store.labHTTPSSeed {
                host = seed.host
                port = String(seed.port)
                store.labHTTPSSeed = nil
            }
            loading = true
            certificateError = nil
            defer { loading = false }
            do { try await store.prepareLabCertificate() }
            catch is CancellationError { return }
            catch { certificateError = error.localizedDescription }
        }
    }

    private func certificate(_ authority: MobileCertificateAuthority) -> some View {
        let bytes = authority.fingerprint.split(separator: ":")
        let rows = [bytes.prefix(16), bytes.suffix(16)].map { $0.joined(separator: ":") }
        return VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("1   在已允许的手机上打开").font(.system(size: 13, weight: .semibold))
                Spacer()
                Menu("导出公开证书") {
                    Button("保存 CER…") { export(authority.certificateDER, pem: false) }
                    Button("保存 PEM…") { export(authority.certificateDER, pem: true) }
                }
                .fixedSize()
                .controlSize(.small)
            }
            HStack {
                Text(downloadURL)
                    .font(.system(size: 14, weight: .semibold, design: .monospaced))
                    .foregroundStyle(WorkspaceTheme.accent)
                    .textSelection(.enabled)
                Spacer()
                Button(copied ? "已复制" : "复制下载地址") {
                    CopyText.toPasteboard(downloadURL)
                    copied = true
                }
                .controlSize(.small)
            }
            Picker("手机系统", selection: $platform) {
                ForEach(Platform.allCases, id: \.self) { item in Text(item.rawValue).tag(item) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text(platform.instruction)
                .fixedSize(horizontal: false, vertical: true)
                .lineSpacing(2)
            HStack {
                Text("安装前核对 \(authority.name) 的 SHA-256 指纹")
                Spacer()
                Button("复制指纹") { CopyText.toPasteboard(authority.fingerprint) }
                    .buttonStyle(.link)
            }
            .foregroundStyle(WorkspaceTheme.muted)
            Text(rows.joined(separator: "\n"))
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(WorkspaceTheme.muted)
                .textSelection(.enabled)
        }
        .padding(12)
        .background(WorkspaceTheme.sidebar, in: RoundedRectangle(cornerRadius: 9))
    }

    private var domains: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("2   添加获准调试的 HTTPS 服务").font(.system(size: 13, weight: .semibold))
                Spacer()
                Toggle("启用手机 HTTPS 调试", isOn: Binding(
                    get: { store.usesMobileCertificate },
                    set: store.setMobileCertificateEnabled
                ))
                .toggleStyle(.switch)
                .controlSize(.small)
            }
            Text("每台测试机信任此证书后再开启。仅下列域名和端口的新连接显示 HTTP/1.1 正文。")
                .foregroundStyle(WorkspaceTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                TextField("确切域名，如 api.test.example", text: $host)
                    .disableAutocorrection(true)
                    .onSubmit(addHost)
                Text("端口")
                TextField("端口", text: $port)
                    .monospacedDigit()
                    .frame(width: 68)
                    .onSubmit(addHost)
                Button("添加域名", action: addHost)
                    .disabled(host.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .textFieldStyle(.roundedBorder)
            .disabled(!settings.enabled)
            .onChange(of: host) { _, _ in actionError = nil }
            .onChange(of: port) { _, _ in actionError = nil }
            if !routes.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 6) {
                        ForEach(routes) { route in
                            HStack {
                                Text("\(route.host):\(String(route.port))")
                                    .font(.system(size: 12, design: .monospaced))
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                                    .help(route.host)
                                    .textSelection(.enabled)
                                Spacer()
                                Button("移除") { settings.remove(id: route.id) }
                                    .controlSize(.small)
                            }
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                }
                .frame(height: 74)
                .background(WorkspaceTheme.sidebar, in: RoundedRectangle(cornerRadius: 8))
            }
            if !settings.enabled {
                HStack {
                    Text("HTTPS 调试已全局暂停。").foregroundStyle(WorkspaceTheme.warning)
                    Button("恢复已配置的服务") { settings.setEnabled(true) }.buttonStyle(.link)
                }
            } else if !routes.isEmpty {
                Text(store.usesMobileCertificate ? "请重新发起请求，在会话详情的「请求」和「响应」中查看正文。" :
                    "添加域名后，请开启上方的「启用手机 HTTPS 调试」。")
                    .foregroundStyle(store.usesMobileCertificate ? WorkspaceTheme.good : WorkspaceTheme.warning)
            }
        }
    }

    private func addHost() {
        guard settings.enabled else { return }
        guard let parsedPort = UInt16(port), parsedPort != 0,
              let parsedHost = OwnedHTTPSRoute.hostname(host) else {
            actionError = "填写确切域名和有效端口。域名不含协议、路径或通配符。"
            return
        }
        if let existing = settings.routes.first(where: { $0.host == parsedHost && $0.port == parsedPort }) {
            actionError = existing.requiresMobileAuthority
                ? "已添加此域名和端口。"
                : "此服务已配置服务端身份。请先在「HTTPS 调试设置」中关闭该服务。"
            return
        }
        do {
            try settings.add(host: parsedHost, port: parsedPort)
            host = ""
            port = "443"
            actionError = nil
        } catch {
            actionError = error.localizedDescription
        }
    }

    private func export(_ der: Data, pem: Bool) {
        let ext = pem ? "pem" : "cer"
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "Liuji-CA." + ext
        panel.title = "保存公开调试证书"
        if let type = UTType(filenameExtension: ext) { panel.allowedContentTypes = [type] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let bytes: Data
            if pem {
                let body = der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
                bytes = Data("-----BEGIN CERTIFICATE-----\n\(body)\n-----END CERTIFICATE-----\n".utf8)
            } else {
                bytes = der
            }
            try bytes.write(to: url, options: .atomic)
            actionError = nil
        } catch {
            actionError = "证书导出失败。\(error.localizedDescription)"
        }
    }
}
