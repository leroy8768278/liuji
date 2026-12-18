import Darwin
import Foundation
import Network
import Security
import SwiftUI

struct MobileProxyPassword: Sendable {
    let value: String

    init() throws {
        var random = [UInt8](repeating: 0, count: 18)
        let status = random.withUnsafeMutableBytes { bytes in
            guard let address = bytes.baseAddress else { return errSecParam }
            return SecRandomCopyBytes(kSecRandomDefault, bytes.count, address)
        }
        guard status == errSecSuccess else { throw MobileProxyError.randomnessUnavailable }

        value = Data(random).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
    }
}

struct MobileProxyConfiguration: Sendable {
    let id = UUID()
    let listenAddress: String
    let clientAddress: String
    let username: String
    let password: String
    let setup: MobileAutoSetup?
    let restrictedTo: String?
    let interface: MobileProxyInterface

    init(interface: MobileProxyInterface, clientAddress: String, pairingPassword: MobileProxyPassword? = nil,
         setup: MobileAutoSetup? = nil, restrictedTo: String? = nil) throws {
        self.setup = setup
        let client = try interface.validatedClient(clientAddress, restrictedTo: restrictedTo)
        self.restrictedTo = restrictedTo
        self.interface = interface
        listenAddress = interface.address
        self.clientAddress = client.address.description
        username = "liuji"
        password = try (pairingPassword ?? MobileProxyPassword()).value
    }

    func authorizes(_ headerValues: [String]) -> Bool {
        guard headerValues.count == 1, let header = headerValues.first else { return false }
        let parts = header.split { $0 == " " || $0 == "\t" }
        let expected = Data("\(username):\(password)".utf8)
        guard parts.count == 2, parts[0].lowercased() == "basic",
              parts[1].utf8.count == (expected.count + 2) / 3 * 4,
              let supplied = Data(base64Encoded: String(parts[1])), supplied.count == expected.count else { return false }
        return zip(expected, supplied).reduce(UInt8.zero) { difference, bytes in
            difference | (bytes.0 ^ bytes.1)
        } == 0
    }

    func isCurrentInterfaceAvailable() -> Bool {
        Self.availableInterfaces().contains(interface)
    }

    static func availableInterfaces() -> [MobileProxyInterface] {
        var first: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&first) == 0, let first else { return [] }
        defer { freeifaddrs(first) }

        var interfaces: Set<MobileProxyInterface> = []
        for pointer in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let entry = pointer.pointee
            let needed = UInt32(IFF_UP | IFF_RUNNING | IFF_BROADCAST)
            let excluded = UInt32(IFF_LOOPBACK | IFF_POINTOPOINT)
            guard entry.ifa_flags & needed == needed, entry.ifa_flags & excluded == 0,
                  let address = MobileIPv4Address(entry.ifa_addr),
                  let netmask = MobileIPv4Address.netmask(entry.ifa_netmask),
                  let privatePrefix = address.privatePrefix else { continue }

            let prefixLength = (~netmask).leadingZeroBitCount
            guard let mask = MobileIPv4Address.subnetMask(prefixLength), mask == netmask,
                  prefixLength >= privatePrefix, address.isUsable(in: mask) else { continue }
            interfaces.insert(MobileProxyInterface(
                name: String(cString: entry.ifa_name), address: address.description, prefixLength: prefixLength
            ))
        }
        return interfaces.sorted { ($0.name, $0.address) < ($1.name, $1.address) }
    }
}

struct MobileProxyInterface: Hashable, Identifiable, Sendable {
    let name: String
    let address: String
    let prefixLength: Int

    var id: String { "\(name):\(address)/\(prefixLength)" }

    func validateClientAddress(_ address: String, restrictedTo: String? = nil) -> String? {
        do {
            _ = try validatedClient(address, restrictedTo: restrictedTo)
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    enum PairingScope { case local, routed }

    // Only the temporary QR listener accepts routed candidates without a preset IP.
    // This check is not authorization to use the proxy.
    func pairingScope(for peer: String, restrictedTo: String?) -> PairingScope? {
        guard let candidate = try? validatedClient(peer, restrictedTo: restrictedTo, forInvitation: true),
              candidate.address.description == peer else { return nil }
        return candidate.scope
    }

    fileprivate func validatedClient(_ input: String, restrictedTo: String?, forInvitation: Bool = false)
        throws -> (address: MobileIPv4Address, scope: PairingScope) {
        guard let server = MobileIPv4Address(address), let privatePrefix = server.privatePrefix,
              let mask = MobileIPv4Address.subnetMask(prefixLength), prefixLength >= privatePrefix,
              server.isUsable(in: mask) else { throw MobileProxyError.interfaceUnavailable }
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let client = MobileIPv4Address(text), client.description == text else {
            throw MobileProxyError.malformedClient
        }
        guard client.bits != server.bits else { throw MobileProxyError.sameAddress }
        // An explicit restriction replaces the local-subnet scope, never adds to it.
        // Check this before the subnet test, including for same-subnet peers.
        if let restrictedTo, restrictedTo != text { throw MobileProxyError.wrongClient }
        guard client.privatePrefix == privatePrefix else { throw MobileProxyError.differentSubnet }
        if client.bits & mask == server.bits & mask {
            guard client.isUsable(in: mask) else { throw MobileProxyError.differentSubnet }
            return (client, .local)
        }
        guard restrictedTo != nil || forInvitation else { throw MobileProxyError.differentSubnet }
        // No remote prefix is known. Do not accept likely network/broadcast endpoints.
        let last = client.bits & 255
        guard last != 0, last != 255 else { throw MobileProxyError.malformedClient }
        return (client, .routed)
    }
}

private struct MobileIPv4Address {
    let bits: UInt32

    init?(_ text: String) {
        guard let address = IPv4Address(text) else { return nil }
        bits = address.rawValue.reduce(0) { ($0 << 8) | UInt32($1) }
    }

    init?(_ address: UnsafePointer<sockaddr>?) {
        guard let address, address.pointee.sa_family == UInt8(AF_INET),
              address.pointee.sa_len >= MemoryLayout<sockaddr_in>.size else { return nil }
        bits = address.withMemoryRebound(to: sockaddr_in.self, capacity: 1) {
            UInt32(bigEndian: $0.pointee.sin_addr.s_addr)
        }
    }

    static func netmask(_ address: UnsafePointer<sockaddr>?) -> UInt32? {
        guard let address, address.pointee.sa_family == UInt8(AF_INET),
              let offset = MemoryLayout<sockaddr_in>.offset(of: \.sin_addr),
              Int(address.pointee.sa_len) > offset else { return nil }

        // Darwin can omit trailing zero bytes in an interface's netmask sockaddr.
        let addressLength = MemoryLayout<in_addr>.size
        let count = min(Int(address.pointee.sa_len) - offset, addressLength)
        let bytes = UnsafeRawBufferPointer(start: UnsafeRawPointer(address).advanced(by: offset), count: count)
        let significant = bytes.reduce(UInt32.zero) { ($0 << 8) | UInt32($1) }
        return significant << ((addressLength - count) * 8)
    }

    var description: String {
        [24, 16, 8, 0].map { String((bits >> $0) & 255) }.joined(separator: ".")
    }

    var privatePrefix: Int? {
        if bits >> 24 == 10 { return 8 }
        if bits >> 20 == 0xAC1 { return 12 }
        if bits >> 16 == 0xC0A8 { return 16 }
        return nil
    }

    func isUsable(in mask: UInt32) -> Bool {
        let host = bits & ~mask
        return host != 0 && host != ~mask
    }

    static func subnetMask(_ prefixLength: Int) -> UInt32? {
        guard (8...30).contains(prefixLength) else { return nil }
        return UInt32.max << (32 - prefixLength)
    }
}

private enum MobileProxyError: LocalizedError {
    case interfaceUnavailable, malformedClient, sameAddress, wrongClient, differentSubnet, randomnessUnavailable

    var errorDescription: String? {
        switch self {
        case .interfaceUnavailable: "该网卡没有可用于手机代理的私有 IPv4 地址。"
        case .malformedClient: "输入手机在当前 Wi-Fi 上的 IPv4 地址。"
        case .sameAddress: "填写手机的地址，须与 Mac 地址不同。"
        case .wrongClient: "只允许指定的手机 IP 接入。"
        case .differentSubnet: "手机与 Mac 不在同一子网。可信内网允许互访时，可勾选「仅允许指定手机 IP」。两端须在同一私有地址段。"
        case .randomnessUnavailable: "无法生成本次接入密码。"
        }
    }
}

struct MobileProxySheet: View {
    private enum AccessMode { case lab, qr, manual }

    @ObservedObject var store: CaptureStore
    @ObservedObject private var pairing: MobilePairingController
    @ObservedObject private var usb: AndroidUSBController
    @State private var confirmUSB = false
    @State private var pinPhone = false
    @State private var accessMode: AccessMode
    @State private var network = MobileWiFiOptions()
    @Environment(\.dismiss) private var dismiss
    @State private var interfaces: [MobileProxyInterface] = []
    @State private var selectedInterfaceID: String?
    @State private var clientAddress = ""
    @State private var startError: String?
    @State private var lastCopied: String?
    @State private var showingCertificate = false
    @State private var confirmSwitch = false

    init(store: CaptureStore) {
        self.store = store
        self.pairing = store.mobilePairing
        self.usb = store.androidUSB
        let single = store.labInterface == nil && (store.mobileConfiguration != nil ||
            store.mobilePairing.session != nil || store.androidUSB.inProgress || store.androidUSB.needsRestore)
        _showingCertificate = State(initialValue: store.labInterface != nil && store.labHTTPSSeed != nil)
        _accessMode = State(initialValue: single ? .qr : .lab)
    }

    private var useQRCode: Bool { accessMode == .qr }
    private var multiple: Bool { accessMode == .lab || store.labInterface != nil }

    private var selectedInterface: MobileProxyInterface? {
        interfaces.first { $0.id == selectedInterfaceID }
    }

    private var mobileRunning: Bool {
        if case .running = store.mobileState { return true }
        return false
    }

    private var editable: Bool { store.mobileState != .starting && !mobileRunning && !pairing.approved && !usb.inProgress }

    private var restrictedTo: String? {
        pinPhone ? clientAddress.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    private var validScope: Bool {
        !pinPhone || (restrictedTo?.isEmpty == false && peerError == nil)
    }

    private var peerError: String? {
        guard !mobileRunning, !clientAddress.isEmpty, let selectedInterface else { return nil }
        return selectedInterface.validateClientAddress(clientAddress, restrictedTo: restrictedTo)
    }

    private var canStart: Bool {
        store.isRunning && editable && selectedInterface != nil && !clientAddress.isEmpty && peerError == nil
    }

    private var setupNetwork: MobileWiFiOptions {
        if network.encryption == "Enterprise" { return MobileWiFiOptions(enterprise: true) }
        return network
    }

    private var invalidProfile: Bool {
        guard pairing.session?.android == false, !setupNetwork.ssid.isEmpty, !setupNetwork.enterprise else { return false }
        return (try? setupNetwork.profile()) == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            if mobileRunning {
                Picker("手机接入步骤", selection: $showingCertificate) {
                    Text(multiple ? "设备与代理" : "代理配置").tag(false)
                    if multiple {
                        Text("证书与 HTTPS").tag(true)
                    } else {
                        Label("扫码安装证书", systemImage: "qrcode").tag(true)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            } else {
                Picker("接入方式", selection: $accessMode) {
                    Text("多设备 · 固定端口").tag(AccessMode.lab)
                    Text("扫码接入").tag(AccessMode.qr)
                    Text("单机手动 / USB").tag(AccessMode.manual)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .disabled(!editable)
            }
            if multiple {
                MobileLabPane(store: store, interfaces: interfaces, selectedInterfaceID: $selectedInterfaceID,
                              refresh: refreshInterfaces, showingCertificate: $showingCertificate)
            } else if mobileRunning && showingCertificate {
                MobileCertificatePane(store: store)
            } else {
                interfaceSection
                if useQRCode && !mobileRunning {
                    MobilePairingPane(pairing: pairing, hasInterface: selectedInterface != nil, refresh: generateCode)
                    if let session = pairing.session, session.clientAddress != nil, !pairing.approved {
                        MobileSetupOptionsView(network: $network, android: session.android)
                    }
                } else {
                    if case let .running(port) = store.mobileState, let configuration = store.mobileConfiguration {
                        connectionStatus
                        if usb.active || usb.busy {
                            Text("手机请求通过本机临时转发，继续使用本次代理认证。无需安装应用或启用 VPN。")
                                .font(.system(size: 12)).foregroundStyle(WorkspaceTheme.muted)
                        } else if let setup = configuration.setup {
                            MobileSetupStatusView(setup: setup)
                            DisclosureGroup("手动代理参数") { credentials(configuration, port: port) }
                                .font(.system(size: 12))
                        } else {
                            credentials(configuration, port: port)
                            DisclosureGroup("手动配置说明") { instructions }.font(.system(size: 12))
                        }
                    } else {
                        instructions
                    }
                }
            }
            if !multiple {
                if !showingCertificate { usbControls }
                footer
            }
        }
        .padding(22)
        .frame(width: multiple ? 610 : 540)
        .foregroundStyle(WorkspaceTheme.ink)
        .background(WorkspaceTheme.canvas)
        .tint(WorkspaceTheme.accent)
        .onAppear {
            if let configuration = store.mobileConfiguration {
                clientAddress = configuration.clientAddress
                pinPhone = pairing.restriction(on: configuration.interface) != nil
            }
            refreshInterfaces()
        }
        .onDisappear {
            if !pairing.approved { pairing.stop() }
        }
        .onChange(of: restrictedTo) { _, address in
            startError = nil
            if !pairing.approved && !mobileRunning && pairing.requestedRestriction != address {
                pairing.stop()
            }
        }
        .onChange(of: useQRCode) { _, enabled in
            if !enabled { pairing.stop() }
        }
        .alert("停止当前手机代理并生成新接入码？", isPresented: $confirmSwitch) {
            Button("取消", role: .cancel) {}
            Button("停止并生成接入码") {
                store.stopMobile()
                accessMode = .qr
                showingCertificate = false
                generateCode()
            }
        } message: {
            Text("请先在手机上恢复之前的 Wi-Fi 代理设置，避免浏览器继续使用已失效的端口。本次密码和连接将失效，已有会话保留。")
        }
        .onChange(of: selectedInterfaceID) { _, _ in
            if !pairing.approved { pairing.stop() }
            if !mobileRunning && !pairing.approved, let selectedInterface {
                let previous = pairing.restriction(on: selectedInterface)
                pinPhone = previous != nil
                clientAddress = previous ?? ""
            }
        }
        .onChange(of: store.mobileState) { _, _ in
            if let configuration = store.mobileConfiguration {
                clientAddress = configuration.clientAddress
                pinPhone = pairing.restriction(on: configuration.interface) != nil
            }
            lastCopied = nil
            if !mobileRunning { showingCertificate = false }
        }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Image(systemName: "wifi")
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(WorkspaceTheme.accent)
                .frame(width: 41, height: 41)
                .background(WorkspaceTheme.accentFill, in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("手机接入").font(.system(size: 20, weight: .semibold)).accessibilityAddTraits(.isHeader)
                Text(multiple ? "多台手机共用一个代理地址。请确保手机与 Mac 在可信内网中互通。" :
                     mobileRunning ? "正在监听，限手机 \(store.mobileConfiguration?.clientAddress ?? clientAddress) 使用。请保持连接同一 Wi-Fi。" :
                     "请确保手机和 Mac 能在可信内网中互相访问。")
                    .font(.system(size: 12))
                    .foregroundStyle(WorkspaceTheme.muted)
            }
        }
    }

    private var interfaceSection: some View {
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 9) {
                Picker("Mac 地址", selection: $selectedInterfaceID) {
                    if interfaces.isEmpty {
                        Text("未找到可接入的网卡").tag(String?.none)
                    }
                    ForEach(interfaces) { interface in
                        Text("\(interface.address)（\(interface.name)）")
                            .tag(Optional(interface.id))
                    }
                }
                .disabled(!editable || interfaces.isEmpty)
                Button(action: refreshInterfaces) {
                    Label("刷新网卡", systemImage: "arrow.clockwise").labelStyle(.iconOnly)
                }
                .disabled(!editable)
                .help("刷新网卡")
            }

            if !mobileRunning {
                Toggle("仅允许指定手机 IP", isOn: Binding(get: { pinPhone }, set: { enabled in
                    pinPhone = enabled
                    if !enabled, let selectedInterface { pairing.remember(nil, on: selectedInterface) }
                }))
                    .disabled(!editable)
                    .help("可选。默认扫码自动识别手机，勾选后只有指定的手机地址可以配对。")
            }
            if pinPhone && !mobileRunning {
                Text("请填写指定手机的 Wi-Fi IPv4 地址。本次只接受该地址。")
                    .foregroundStyle(WorkspaceTheme.muted)
            } else if !useQRCode && !mobileRunning {
                Text("请填写手机 Wi-Fi 详情中的 IP 地址。开启手机代理后才会分配端口。")
                    .foregroundStyle(WorkspaceTheme.muted)
            }
            if !useQRCode || mobileRunning || pinPhone {
                HStack(spacing: 9) {
                    Text("手机 IPv4")
                    TextField("手机 IPv4", text: $clientAddress, prompt: Text("例如 192.168.1.25"))
                        .labelsHidden()
                        .font(.system(size: 12, design: .monospaced))
                        .textFieldStyle(.roundedBorder)
                        .disableAutocorrection(true)
                        .disabled(!editable)
                        .onChange(of: clientAddress) { _, _ in startError = nil }
                }

                if let error = startError ?? peerError {
                    Label(error, systemImage: "exclamationmark.circle")
                        .foregroundStyle(WorkspaceTheme.warning)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .font(.system(size: 12))
        .padding(12)
        .background(WorkspaceTheme.sidebar, in: RoundedRectangle(cornerRadius: 9))
    }

    private var usbControls: some View {
        HStack(spacing: 10) {
            if usb.needsRestore {
                Button("恢复手机代理", action: usb.restore)
            } else if usb.inProgress {
                if usb.active { Label("USB 已连接", systemImage: "cable.connector") }
                else { ProgressView().controlSize(.small) }
            } else if !pairing.approved && store.mobileConfiguration?.setup?.android != false {
                Button("USB 免安装") { confirmUSB = true }
                    .disabled(selectedInterface == nil || store.isStopping || store.mobileState == .starting)
                    .alert("为已授权的 Android 手机开启临时代理？", isPresented: $confirmUSB) {
                        Button("取消", role: .cancel) {}
                        Button("开启 USB 代理") {
                            if let selectedInterface { usb.start(interface: selectedInterface, store: store) }
                        }
                    } message: {
                        Text("仅连接一台已授权 USB 调试的手机。流迹将读取其 Wi-Fi 地址，通过 USB 临时运行转发程序并设置手机系统代理。流量经 Wi-Fi 发到这台 Mac。无需安装应用或启用 VPN。请先停止代理再拔线，停止时将恢复原设置。")
                    }
            }
            if let message = usb.message {
                Text(message).foregroundStyle(usb.needsRestore ? WorkspaceTheme.warning : WorkspaceTheme.muted)
            } else if !pairing.approved && store.mobileConfiguration?.setup?.android != false {
                Text("Android 已授权 USB 调试时可直接接入，需要 Wi-Fi 互通。")
                    .foregroundStyle(WorkspaceTheme.muted)
            }
            Spacer(minLength: 0)
        }
        .font(.system(size: 12))
        .fixedSize(horizontal: false, vertical: true)
    }

    private var connectionStatus: some View {
        VStack(alignment: .leading, spacing: 5) {
            Label(store.mobileDiagnostics.message, systemImage: store.mobileDiagnostics.warning ? "exclamationmark.triangle" : "info.circle")
                .foregroundStyle(store.mobileDiagnostics.warning ? WorkspaceTheme.warning : WorkspaceTheme.muted)
                .fixedSize(horizontal: false, vertical: true)
            if !store.recordingEnabled || store.source != .live {
                Button("返回实时视图并继续录制", action: store.resumeMobileCapture).buttonStyle(.link)
            }
        }
        .font(.system(size: 12))
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func credentials(_ configuration: MobileProxyConfiguration, port: UInt16) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            copyable("代理服务器", value: configuration.listenAddress)
            copyable("代理端口", value: String(port))
            copyable("用户名", value: configuration.username)
            copyable("本次密码", value: configuration.password)
        }
        .padding(12)
        .background(WorkspaceTheme.accentFill, in: RoundedRectangle(cornerRadius: 9))
    }

    private func copyable(_ title: String, value: String) -> some View {
        HStack(spacing: 10) {
            Text(title).frame(width: 74, alignment: .leading)
            Text(value)
                .font(.system(size: 12, weight: .medium, design: .monospaced))
                .textSelection(.enabled)
            Spacer()
            Button {
                CopyText.toPasteboard(value)
                lastCopied = title
            } label: {
                Label(lastCopied == title ? "已复制" : "复制\(title)",
                      systemImage: lastCopied == title ? "checkmark" : "doc.on.doc")
                    .labelStyle(.iconOnly)
            }
            .buttonStyle(.borderless)
            .help(lastCopied == title ? "已复制" : "复制\(title)")
        }
        .font(.system(size: 12))
    }

    private var instructions: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("在手机上配置手动 HTTP 代理").font(.system(size: 13, weight: .semibold))
            Text("iPhone 上打开设置 → Wi-Fi → 当前网络详情 → 配置代理 → 手动。填写 Mac 地址和端口，再启用认证并输入本次用户名和密码。")
            Text("Android 仅填写服务器和端口可能无法通过代理认证。若客户端不能输入用户名和密码，请恢复原 Wi-Fi 代理设置，再用扫码接入。")
            Text(mobileRunning ? "调试自有 HTTPS 服务时，可切换到「扫码安装证书」。结束后请在手机上关闭代理。" :
                 "开启手机代理后，可扫码安装用于自有 HTTPS 服务的流迹证书。")
        }
        .font(.system(size: 12))
        .foregroundStyle(WorkspaceTheme.muted)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var footer: some View {
        HStack(spacing: 9) {
            switch store.mobileState {
            case let .failed(message):
                if pairing.session == nil {
                    Label(message, systemImage: "exclamationmark.circle")
                        .foregroundStyle(WorkspaceTheme.failure)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .starting:
                ProgressView().controlSize(.small)
                Text("正在开启")
            case .running:
                Label("正在监听", systemImage: "circle.fill").foregroundStyle(WorkspaceTheme.good)
            case .stopped:
                if case let .failed(message) = store.state, pairing.session == nil {
                    Label(useQRCode ? "上次本机监听失败，确认接入时将重试。" : message, systemImage: "exclamationmark.circle")
                        .foregroundStyle(WorkspaceTheme.failure)
                        .help(message)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Button(pairing.session != nil && !pairing.approved ? "取消" : "完成") { dismiss() }
                .keyboardShortcut(.cancelAction)
            if mobileRunning {
                if !showingCertificate && !usb.inProgress {
                    Button(store.mobileConfiguration?.setup == nil ? "改用扫码接入…" : "重新扫码接入…") {
                        confirmSwitch = true
                    }.disabled(selectedInterface == nil)
                }
                Button("停止手机代理", action: store.stopMobile)
            } else if useQRCode {
                if !pairing.approved, pairing.session?.clientAddress != nil {
                    Button("拒绝并刷新", action: generateCode)
                    Button("确认接入") { pairing.approve(using: store, network: setupNetwork) }
                        .buttonStyle(.borderedProminent)
                        .disabled(store.isStopping || invalidProfile)
                } else if pairing.session == nil {
                    Button(pairing.error == nil ? "生成接入码" : "重新生成", action: generateCode)
                        .keyboardShortcut(.defaultAction)
                        .disabled(!editable || !validScope || selectedInterface == nil || pairing.preparing || store.isStopping)
                }
            } else if !store.isRunning {
                Button("开启本机代理", action: store.startForMobile)
                    .keyboardShortcut(.defaultAction)
                    .disabled(store.state == .starting || store.isStopping || usb.inProgress)
            } else {
                Button("开启手机代理", action: start)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canStart)
            }
        }
        .font(.system(size: 12))
    }

    private func generateCode() {
        guard let selectedInterface, editable, validScope else { return }
        network = .current(selectedInterface.name)
        pairing.start(interface: selectedInterface, store: store, restrictedTo: restrictedTo)
    }

    private func refreshInterfaces() {
        if !pairing.approved { pairing.stop() }
        interfaces = MobileProxyConfiguration.availableInterfaces()
        let activeAddress = store.labInterface?.address ?? store.mobileConfiguration?.listenAddress
        if let active = interfaces.first(where: { $0.address == activeAddress }) {
            selectedInterfaceID = active.id
        } else if selectedInterface == nil {
            selectedInterfaceID = interfaces.first { pairing.restriction(on: $0) != nil }?.id ?? interfaces.first?.id
        }
        startError = nil
    }

    private func start() {
        guard let selectedInterface else { return }
        do {
            let configuration = try MobileProxyConfiguration(interface: selectedInterface, clientAddress: clientAddress, restrictedTo: restrictedTo)
            store.startMobile(configuration)
        } catch {
            startError = error.localizedDescription
        }
    }
}
