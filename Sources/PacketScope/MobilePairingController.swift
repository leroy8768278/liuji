import Foundation
import Combine

/// Owned by the store so that, after Mac approval, the phone can finish
/// retrieving its settings even if the user immediately closes the sheet.
@MainActor
final class MobilePairingController: ObservableObject {
    @Published private(set) var session: MobilePairingSession?
    @Published private(set) var error: String?
    @Published private(set) var preparing = false
    private let listener = MobilePairingListener()
    private var timeout: Task<Void, Never>?

    var approved: Bool { session?.approvedID != nil }

    func start(interface: MobileProxyInterface, store: CaptureStore) {
        stop()
        preparing = true
        do {
            try listener.start(interface: interface, onReady: { [weak self] port in
                guard let self else { return }
                do {
                    self.session = try MobilePairingSession(interface: interface, port: port)
                    self.preparing = false
                    self.timeout = Task { [weak self] in
                        do { try await Task.sleep(for: .seconds(MobilePairingSession.lifetime)) } catch { return }
                        self?.fail("接入码已过期，请重新生成。")
                    }
                } catch { self.fail(error.localizedDescription) }
            }, onFailure: { [weak self] message in
                self?.fail(message)
            }, handle: { [weak self, weak store] peer, port, head in
                guard let self, let store, var session = self.session, session.url.port == Int(port) else {
                    return MobilePairingSession.rejected
                }
                let proxyPort: UInt16?
                if case let .running(port) = store.mobileState { proxyPort = port } else { proxyPort = nil }
                let response = session.respond(peer: peer, head: head, active: store.mobileConfiguration, proxyPort: proxyPort)
                if session.consumed {
                    self.timeout?.cancel()
                    self.timeout = nil
                    self.listener.finish()
                    self.session = nil
                } else if session.clientAddress != self.session?.clientAddress {
                    self.session = session
                }
                return response
            })
        } catch { fail(error.localizedDescription) }
    }

    func approve(using store: CaptureStore, network: MobileWiFiOptions = .init()) {
        guard !approved, session?.clientAddress != nil else { return }
        do {
            guard let configuration = try session?.approve(network: network) else { return }
            Task { [weak self, weak store] in
                guard let self, let store, self.session?.approvedID == configuration.id else { return }
                do {
                    _ = try await store.readyListener(allowPortFallback: true)
                    guard self.session?.approvedID == configuration.id else { return }
                    guard let session = self.session, session.expiresAt > Date(),
                          !store.isStopping, store.isRunning, store.mobileConfiguration == nil else {
                        self.fail("无法接入，请重新生成接入码。")
                        return
                    }
                    store.startMobile(configuration)
                } catch {
                    if self.session?.approvedID == configuration.id { self.fail(error.localizedDescription) }
                }
            }
        } catch { fail("接入码已失效，请重新生成。") }
    }

    func stop() {
        timeout?.cancel()
        timeout = nil
        if session != nil || preparing { listener.stop() }
        session = nil
        error = nil
        preparing = false
    }

    private func fail(_ message: String) {
        stop()
        error = message
    }
}
