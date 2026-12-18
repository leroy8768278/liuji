/// Events contain no peer addresses, request data, or credentials.
enum MobileProxyEvent: Equatable, Sendable {
    case peerRejected, connected
    case authenticationMissing, authenticationInvalid, authenticated
    case sessionPublished
}

struct MobileProxyDiagnostics: Equatable, Sendable {
    private var status: MobileProxyEvent?

    mutating func record(_ event: MobileProxyEvent) {
        // Unrelated devices and speculative sockets should not overwrite the
        // result of a real proxy request. Repeated successes stay stable too.
        switch event {
        case .peerRejected where status != nil: return
        case .connected where status != nil && status != .peerRejected: return
        case .authenticated where status == .sessionPublished: return
        default: status = event
        }
    }

    var warning: Bool {
        switch status {
        case .peerRejected, .authenticationMissing, .authenticationInvalid: true
        default: false
        }
    }

    var message: String {
        switch status {
        case nil: "尚未收到手机连接。请核对代理地址和端口，确认 Wi-Fi 允许设备互访。"
        case .peerRejected: "已拒绝地址不符的连接。请核对手机当前的 Wi-Fi IPv4 地址。"
        case .connected: "手机已连到此端口，尚未收到已认证的代理请求。请在浏览器打开新网页。"
        case .authenticationMissing: "手机未发送代理认证信息（407）。请在客户端输入本次凭据，或用 Android 助手扫码接入。"
        case .authenticationInvalid: "代理认证失败（407）。请核对本次用户名和密码，旧凭据已失效。"
        case .authenticated: "代理认证已通过，暂未生成会话。请在浏览器打开新网页。"
        case .sessionPublished: "已收到手机代理请求。若列表为空，请检查实时录制状态和筛选条件。"
        }
    }
}

extension MobileProxyConfiguration {
    func authenticationEvent(_ values: [String]) -> MobileProxyEvent {
        guard !values.isEmpty else { return .authenticationMissing }
        return authorizes(values) ? .authenticated : .authenticationInvalid
    }
}
