import Combine
import CryptoKit
import Foundation

struct AndroidUSBError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

/// A USB transport ID is short-lived. Never substitute another connected device
/// during a session or restore a backup based only on the phone's Wi-Fi IP.
struct AndroidUSBDevice: Sendable {
    let path: String
    let transport: String
    let fingerprint: String
    let ip: String

    private static let connectionError = AndroidUSBError("请用数据线连接一台 Android 手机，解锁并授权这台 Mac 进行 USB 调试。")

    static func identify(_ listing: String) throws -> (transport: String, fingerprint: String) {
        let rows = listing.split(separator: "\n").map { $0.split(whereSeparator: \.isWhitespace) }
            .filter { $0.count > 2 && $0.dropFirst(2).contains { $0.hasPrefix("usb:") } }
        guard rows.count == 1, let row = rows.first, row[1] == "device",
              let field = row.first(where: { $0.hasPrefix("transport_id:") }),
              let id = UInt32(field.dropFirst("transport_id:".count)), id > 0 else { throw connectionError }
        return (String(id), SHA256.hash(data: Data(row[0].utf8)).map { String(format: "%02x", $0) }.joined())
    }

    static func discover(forRestore: Bool = false) throws -> Self {
        let sdk = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Android/sdk/platform-tools/adb")
        guard let path = [sdk.path, "/opt/homebrew/bin/adb", "/usr/local/bin/adb"]
            .first(where: FileManager.default.isExecutableFile(atPath:)) else {
            throw AndroidUSBError("找不到 adb，请在 Mac 安装 Android SDK Platform Tools。")
        }
        let match = try identify(run(path, ["devices", "-l"]))
        var address = ""
        if !forRestore {
            let result = try run(path, ["-t", match.transport, "shell", "ip -4 -o addr show dev wlan0"])
            let fields = result.split(whereSeparator: \.isWhitespace)
            guard let i = fields.firstIndex(of: "inet"), i + 1 < fields.count,
                  let ip = fields[i + 1].split(separator: "/").first else {
                throw AndroidUSBError("无法读取手机 Wi-Fi 地址。请连接可信 Wi-Fi 后重试。")
            }
            address = String(ip)
        }
        return Self(path: path, transport: match.transport, fingerprint: match.fingerprint, ip: address)
    }

    private static func run(_ path: String, _ args: [String]) throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        p.standardOutput = out
        p.standardError = FileHandle.nullDevice
        p.standardInput = FileHandle.nullDevice
        try p.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + 10) { if p.isRunning { p.terminate() } }
        let bytes = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationStatus == 0 else { throw connectionError }
        return String(decoding: bytes, as: UTF8.self)
    }

    @discardableResult
    func adb(_ args: [String]) throws -> String {
        try Self.run(path, ["-t", transport] + args)
    }

    func stage(restoreOnly: Bool) throws -> String {
        guard let script = Bundle.main.url(forResource: "android-usb-session", withExtension: "sh"),
              let apk = MobileAutoSetup.apkURL else {
            throw AndroidUSBError("当前版本未包含 Android 组件，请使用完整安装包。")
        }
        let dir = "/data/local/tmp/liuji-" + UUID().uuidString.lowercased().replacingOccurrences(of: "-", with: "")
        try adb(["shell", "mkdir -m 700 \(dir)"])
        do {
            try adb(["push", script.path, dir + "/session.sh"])
            if !restoreOnly {
                try adb(["push", apk.path, dir + "/relay.apk"])
                try adb(["shell", "chmod 400 \(dir)/relay.apk"])
            }
            return dir
        } catch {
            cleanup(dir)
            throw error
        }
    }

    func cleanup(_ dir: String) {
        _ = try? adb(["shell", "rm -f \(dir)/session.sh \(dir)/relay.apk && rmdir \(dir)"])
    }
}

struct AndroidUSBRecovery: Codable, Equatable {
    let device: String
    let port: UInt16
    let original: String

    init?(message: String, device: String) {
        let fields = message.split(separator: " ")
        guard fields.count == 3, fields[0] == "PREPARE", let port = UInt16(fields[1]), port > 0,
              fields[2] == "null" || fields[2] == ":0" else { return nil }
        self.device = device
        self.port = port
        self.original = String(fields[2])
    }

    func restore() throws {
        let phone = try AndroidUSBDevice.discover(forRestore: true)
        guard device == phone.fingerprint, ["null", ":0"].contains(original), port > 0 else {
            throw AndroidUSBError("请重新连接上次使用 USB 接入的那台 Android 手机。")
        }
        let directory = try phone.stage(restoreOnly: true)
        defer { phone.cleanup(directory) }
        let response = try phone.adb(["shell", "sh \(directory)/session.sh restore \(port) \(original)"])
        guard response.split(separator: "\n").contains("RESTORED") else {
            throw AndroidUSBError("手机代理尚未恢复。请检查 USB 调试授权，重新连接后重试。")
        }
    }
}

@MainActor
final class AndroidUSBController: ObservableObject {
    @Published private(set) var busy = false
    @Published private(set) var active = false
    @Published private(set) var message: String?
    @Published private(set) var recovery: AndroidUSBRecovery? {
        didSet {
            if let recovery {
                UserDefaults.standard.set(try? JSONEncoder().encode(recovery), forKey: Self.key)
            } else { UserDefaults.standard.removeObject(forKey: Self.key) }
        }
    }
    private static let key = "androidUSBRecovery"
    private var task: Task<Void, Never>?
    private var process: Process?
    private var input: FileHandle?
    private var stopping = false
    var inProgress: Bool { task != nil }
    var needsRestore: Bool { recovery != nil && !inProgress }

    init() {
        recovery = UserDefaults.standard.data(forKey: Self.key).flatMap { try? JSONDecoder().decode(AndroidUSBRecovery.self, from: $0) }
        if recovery != nil { message = "上次 USB 接入可能未正常结束，请连接原手机并恢复代理。" }
    }

    func start(interface: MobileProxyInterface, store: CaptureStore) {
        guard !inProgress, !busy, recovery == nil, !store.isStopping else { return }
        busy = true
        stopping = false
        message = "正在识别 USB 手机并验证代理…"
        store.mobilePairing.stop()
        task = Task {
            var created: UUID?
            do {
                let phone = try await Task.detached { try AndroidUSBDevice.discover() }.value
                guard !stopping else { throw CancellationError() }
                let config: MobileProxyConfiguration
                if let current = store.mobileConfiguration {
                    guard current.clientAddress == phone.ip, current.listenAddress == interface.address else {
                        throw AndroidUSBError("USB 手机与当前配对地址不一致，请先停止原手机代理。")
                    }
                    config = current
                } else {
                    config = try MobileProxyConfiguration(interface: interface, clientAddress: phone.ip, restrictedTo: phone.ip)
                    _ = try await store.readyListener(allowPortFallback: true)
                    guard !stopping, !store.isStopping, store.mobileConfiguration == nil else { throw CancellationError() }
                    created = config.id
                    store.startMobile(config)
                }
                for _ in 0..<100 where store.mobileState == .starting && !stopping {
                    try await Task.sleep(for: .milliseconds(50))
                }
                guard !stopping, store.mobileConfiguration?.id == config.id,
                      case let .running(port) = store.mobileState else {
                    throw AndroidUSBError("手机监听未就绪，请刷新网卡后重试。")
                }
                try await relay(phone, config, port: port, store: store)
                message = "USB 转发已结束，手机代理已恢复。"
            } catch {
                message = stopping && recovery == nil ? "USB 接入已停止。" : error.localizedDescription
            }
            if recovery != nil { message = "尚未确认手机代理已恢复。请重新连接原手机并点「恢复手机代理」。" }
            process = nil
            input = nil
            task = nil
            active = false
            busy = false
            if let created, store.mobileConfiguration?.id == created { store.stopMobile() }
        }
    }

    private func relay(_ phone: AndroidUSBDevice, _ configuration: MobileProxyConfiguration,
                       port: UInt16, store: CaptureStore) async throws {
        let dir = try await Task.detached { try phone.stage(restoreOnly: false) }.value
        let child = Process(), pipe = Pipe(), out = Pipe()
        child.executableURL = URL(fileURLWithPath: phone.path)
        child.arguments = ["-t", phone.transport, "shell", "-T", "sh \(dir)/session.sh"]
        child.standardInput = pipe
        child.standardOutput = out
        child.standardError = FileHandle.nullDevice
        defer {
            try? pipe.fileHandleForWriting.close()
            if child.isRunning { child.terminate() }
            Task.detached { phone.cleanup(dir) }
        }
        guard !stopping, configuration.id == store.mobileConfiguration?.id else { throw CancellationError() }
        try child.run()
        process = child
        input = pipe.fileHandleForWriting
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        // The password is only sent through this USB pipe, never in adb arguments or on disk.
        let line = "\(configuration.listenAddress) \(port) \(configuration.username) \(configuration.password) \(phone.ip)\n"
        try pipe.fileHandleForWriting.write(contentsOf: Data(line.utf8))
        let timeout = Task {
            try await Task.sleep(for: .seconds(18))
            if !active, process === child { stop() }
        }
        defer { timeout.cancel() }
        var restored = false
        var failure: String?
        for try await event in out.fileHandleForReading.bytes.lines {
            if let record = AndroidUSBRecovery(message: event, device: phone.fingerprint) {
                recovery = record
            } else if let record = recovery, event == "READY \(record.port)", !stopping {
                active = true
                busy = false
                store.resumeMobileCapture()
                message = "USB 免安装已启用。请保持 USB 和 Wi-Fi 连接，拔线前先停止代理。"
            } else if event == "RESTORED" {
                restored = true
                recovery = nil
            } else if event == "ERROR EXISTING_PROXY" {
                failure = "手机已有全局代理，未覆盖原配置。"
            } else if event == "ERROR RELAY" {
                failure = "手机无法连接流迹，请核对 Mac 地址并确认 Wi-Fi 允许设备互访。"
            } else if event == "ERROR SETTINGS" {
                failure = "手机系统代理设置失败，请检查 USB 调试授权。"
            }
        }
        if let failure { throw AndroidUSBError(failure) }
        guard restored, active || stopping else {
            throw AndroidUSBError("USB 转发未就绪，请检查调试授权、Wi-Fi 互访及手机系统代理设置。")
        }
    }

    func stop() {
        guard inProgress, !stopping else { return }
        stopping = true
        busy = true
        message = "正在停止 USB 转发并恢复手机代理…"
        try? input?.write(contentsOf: Data("STOP\n".utf8))
        try? input?.close()
        if let child = process {
            Task {
                try? await Task.sleep(for: .seconds(8))
                if child.isRunning { child.terminate() }
            }
        }
    }

    func restore() {
        guard let record = recovery, !inProgress, !busy else { return }
        busy = true
        task = Task {
            do {
                try await Task.detached { try record.restore() }.value
                recovery = nil
                message = "已检查并恢复手机代理。"
            } catch { message = error.localizedDescription }
            busy = false
            task = nil
        }
    }

    func stopAndWait() async -> Bool {
        if inProgress { stop() }
        await task?.value
        return recovery == nil
    }
}
