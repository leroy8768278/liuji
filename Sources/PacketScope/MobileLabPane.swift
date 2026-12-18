import SwiftUI

/// A fixed endpoint and a per-listener IP allowlist. Opening or dismissing this
/// sheet must not change any phone's Wi-Fi settings or grant it access.
struct MobileLabPane: View {
    @ObservedObject var store: CaptureStore
    let interfaces: [MobileProxyInterface]
    @Binding var selectedInterfaceID: String?
    let refresh: () -> Void
    @Binding var showingCertificate: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var portText = ""
    @State private var address = ""
    @State private var name = ""
    @State private var error: String?
    @State private var copied = false
    @FocusState private var editingName: Bool

    private var interface: MobileProxyInterface? {
        store.labInterface ?? interfaces.first { $0.id == selectedInterfaceID }
    }

    private var running: Bool {
        if case .running = store.mobileState { return store.labInterface != nil }
        return false
    }

    private var busy: Bool { store.isStopping || store.mobileState == .starting }

    private var port: UInt16? {
        guard let port = UInt16(portText), port >= 1024 else { return nil }
        return port
    }

    private var inputIP: String { address.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var editingDevice: Bool { store.labDevices.contains { $0.address == inputIP } }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if running && showingCertificate, let interface {
                MobileLabHTTPSPane(store: store, settings: store.ownedHTTPS,
                                   downloadURL: "http://\(interface.address):\(store.labPort)/ca")
            } else {
                endpoint
                deviceList
                if let message = statusMessage {
                    Label(message, systemImage: "exclamationmark.circle")
                        .foregroundStyle(WorkspaceTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            footer
        }
        .font(.system(size: 12))
        .onAppear { portText = String(store.labPort) }
        .onChange(of: selectedInterfaceID) { _, _ in
            error = nil
            copied = false
        }
        .onChange(of: portText) { _, _ in error = nil }
        .onChange(of: address) { _, _ in error = nil }
        .onChange(of: name) { _, _ in error = nil }
    }

    private var statusMessage: String? {
        if let error { return error }
        if interface == nil { return "未找到可信内网地址，请连接 Wi-Fi 后刷新网卡。" }
        if port == nil { return "请输入 1024 到 65535 之间的固定端口。" }
        if case let .failed(message) = store.mobileState { return message }
        return nil
    }

    private var endpoint: some View {
        VStack(alignment: .leading, spacing: 9) {
            if running, let interface {
                HStack(spacing: 10) {
                    Text("代理服务器")
                    Text(interface.address)
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                    Text("端口").padding(.leading, 12)
                    Text(String(store.labPort))
                        .font(.system(size: 14, weight: .semibold, design: .monospaced))
                        .textSelection(.enabled)
                    Spacer()
                    Button(copied ? "已复制" : "复制地址和端口") {
                        CopyText.toPasteboard("\(interface.address):\(store.labPort)")
                        copied = true
                    }
                    .controlSize(.small)
                }
                Text("在每台手机的 Wi-Fi 详情中选择手动代理，分别填入服务器和端口，关闭认证。手机发起请求后，在下方核对 IP 并允许接入，再刷新手机页面。")
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(WorkspaceTheme.muted)
            } else {
                HStack(spacing: 9) {
                    Picker("Mac 地址", selection: $selectedInterfaceID) {
                        if interfaces.isEmpty {
                            Text("未找到网卡").tag(String?.none)
                        }
                        ForEach(interfaces) { item in
                            Text("\(item.address)（\(item.name)）").tag(Optional(item.id))
                        }
                    }
                    .disabled(interfaces.isEmpty)
                    Button(action: refresh) {
                        Label("刷新网卡", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                    }
                    .help("刷新网卡")
                    Text("固定端口").padding(.leading, 6)
                    TextField("固定端口", text: $portText)
                        .labelsHidden()
                        .monospacedDigit()
                        .frame(width: 74)
                        .textFieldStyle(.roundedBorder)
                }
                .disabled(busy)
                Text("开启代理后，将手机 Wi-Fi 代理设为此 Mac 地址和端口。无需扫码或安装助手。")
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(WorkspaceTheme.muted)
            }
        }
        .padding(12)
        .background(running ? WorkspaceTheme.accentFill : WorkspaceTheme.sidebar, in: RoundedRectangle(cornerRadius: 9))
    }

    private var deviceList: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack {
                Text("接入设备").font(.system(size: 13, weight: .semibold))
                Text("已允许 \(store.labDevices.count) 台")
                    .foregroundStyle(WorkspaceTheme.muted)
                Spacer()
                if !store.labPending.isEmpty {
                    Text("待确认 \(store.labPending.count) 台").foregroundStyle(WorkspaceTheme.warning)
                }
            }
            if store.labDevices.isEmpty && store.labPending.isEmpty {
                VStack(spacing: 7) {
                    Image(systemName: "iphone")
                        .font(.system(size: 20))
                        .foregroundStyle(WorkspaceTheme.accent)
                    Text(running ? "等待手机发起请求" : "可先开启代理，等待手机连接")
                        .fontWeight(.medium)
                    Text("也可以在下方直接添加手机 Wi-Fi 详情中的 IPv4 地址。")
                        .foregroundStyle(WorkspaceTheme.muted)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 129)
                .background(WorkspaceTheme.sidebar, in: RoundedRectangle(cornerRadius: 8))
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(store.labPending, id: \.self) { ip in
                            HStack(spacing: 10) {
                                Label("待确认", systemImage: "questionmark.circle")
                                    .foregroundStyle(WorkspaceTheme.warning)
                                Text(ip).monospacedDigit().textSelection(.enabled)
                                Spacer()
                                Button("填写别名…") { edit(ip: ip, alias: "") }
                                Button("允许接入") { allow(ip: ip, alias: ip == inputIP ? name : "") }
                                    .help("请先核对手机的 Wi-Fi IP 地址。允许后请在手机上刷新页面。")
                            }
                            .frame(height: 30)
                        }
                        ForEach(store.labDevices) { device in
                            deviceRow(device)
                        }
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                }
                .frame(height: 129)
                .background(WorkspaceTheme.sidebar, in: RoundedRectangle(cornerRadius: 8))
            }
            HStack(spacing: 8) {
                TextField("手机 IPv4", text: $address, prompt: Text("手机 IPv4 地址"))
                    .monospacedDigit()
                    .onSubmit { submitDevice() }
                TextField("设备别名（选填）", text: $name)
                    .focused($editingName)
                    .onSubmit { submitDevice() }
                Button(editingDevice ? "更新别名" : "允许接入", action: submitDevice)
                    .disabled(interface == nil || inputIP.isEmpty)
            }
            .textFieldStyle(.roundedBorder)
            .disabled(busy)
            Text("仅允许已核对的测试机 IP。地址变更时请移除旧地址，停止代理后本次授权失效。")
                .foregroundStyle(WorkspaceTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func deviceRow(_ device: CapturePhoneDevice) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "iphone").foregroundStyle(WorkspaceTheme.accent)
            if device.name != device.address && !device.name.isEmpty {
                Text(device.name).fontWeight(.medium).lineLimit(1).help(device.name)
            }
            Text(device.address).monospacedDigit().textSelection(.enabled).fixedSize()
            Spacer(minLength: 0)
            if let seen = store.labSeen[device.id] {
                Text("最近 \(seen.formatted(date: .omitted, time: .standard))")
                    .foregroundStyle(WorkspaceTheme.good)
                    .help("最近一次收到此设备的连接")
            } else {
                Text(running ? "等待连接" : "已允许").foregroundStyle(WorkspaceTheme.muted)
            }
            Button {
                edit(ip: device.address, alias: device.name == device.address ? "" : device.name)
            } label: {
                Label("编辑别名", systemImage: "pencil").labelStyle(.iconOnly)
            }
            .help("编辑别名")
            Button("移除") {
                store.removeLabDevice(id: device.id)
                if inputIP == device.address {
                    address = ""
                    name = ""
                }
            }
                .help("停止允许此 IP 访问手机代理")
        }
        .frame(height: 30)
    }

    private var footer: some View {
        HStack(spacing: 10) {
            if busy {
                ProgressView().controlSize(.small)
                Text(store.isStopping ? "正在停止" : "正在开启")
            } else if running {
                Label("正在监听", systemImage: "circle.fill").foregroundStyle(WorkspaceTheme.good)
                if showingCertificate && (store.labDevices.isEmpty || !store.labPending.isEmpty) {
                    Button(store.labPending.isEmpty ? "先允许设备接入" : "待确认 \(store.labPending.count) 台") {
                        showingCertificate = false
                    }
                    .buttonStyle(.link)
                } else if !store.recordingEnabled || store.source != .live {
                    Button("返回实时录制", action: store.resumeMobileCapture).buttonStyle(.link)
                }
            } else {
                Text("开启后可安装证书并设置 HTTPS 调试。").foregroundStyle(WorkspaceTheme.muted)
            }
            Spacer(minLength: 0)
            if running {
                Button("停止手机代理", action: store.stopMobile)
                    .help("请先在手机上恢复原 Wi-Fi 代理，避免无法上网。")
            }
            Button("完成") { dismiss() }
                .keyboardShortcut(.cancelAction)
            if !running {
                Button("开启多设备代理") {
                    guard let interface, let port else { return }
                    error = nil
                    do { try store.startLab(interface: interface, port: port) }
                    catch { self.error = error.localizedDescription }
                }
                .buttonStyle(.borderedProminent)
                .disabled(interface == nil || port == nil || busy)
            }
        }
    }

    private func edit(ip: String, alias: String) {
        address = ip
        name = alias
        editingName = true
    }

    private func submitDevice() {
        guard !inputIP.isEmpty else { return }
        allow(ip: inputIP, alias: name)
    }

    private func allow(ip: String, alias: String) {
        guard let interface, !busy else { return }
        do {
            try store.addLabDevice(name: alias.trimmingCharacters(in: .whitespacesAndNewlines),
                                   address: ip, interface: interface)
            if ip == inputIP {
                address = ""
                name = ""
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
