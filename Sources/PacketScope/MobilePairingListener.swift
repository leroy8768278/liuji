import Foundation
import Network

/// Temporary, single-request HTTP connections, separate from both proxy listeners.
@MainActor
final class MobilePairingListener {
    typealias Handler = @MainActor @Sendable (_ peer: String, _ port: UInt16, _ head: Data) -> Data

    private var listener: NWListener?
    private var clients: [UUID: NWConnection] = [:]
    private static let maxHeadSize = 16 * 1024
    private static let delimiter = Data("\r\n\r\n".utf8)

    func start(interface: MobileProxyInterface, restrictedTo: String?,
               onReady: @escaping @MainActor @Sendable (UInt16) -> Void,
               onFailure: @escaping @MainActor @Sendable (String) -> Void,
               onRejectedPeer: @escaping @MainActor @Sendable () -> Void,
               handle: @escaping Handler) throws {
        stop()
        guard MobileProxyConfiguration.availableInterfaces().contains(interface),
              let address = IPv4Address(interface.address) else {
            throw NSError(domain: "PacketScope.Pairing", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "选定的内网地址已不可用，请刷新网卡。"])
        }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(address), port: .any)
        let server = try NWListener(using: parameters)
        listener = server

        // The listener and all accepted connections deliver their callbacks on .main.
        server.stateUpdateHandler = { [weak self, weak server] state in
            MainActor.assumeIsolated {
                guard let self, let server, self.listener === server else { return }
                switch state {
                case .ready:
                    guard let port = server.port?.rawValue, port != 0 else {
                        self.stop()
                        onFailure("无法获取扫码接入端口，请重试。")
                        return
                    }
                    onReady(port)
                case let .failed(error), let .waiting(error):
                    self.stop()
                    onFailure("无法开启扫码接入。\(error.localizedDescription)")
                default: break
                }
            }
        }
        server.newConnectionHandler = { [weak self, weak server] connection in
            MainActor.assumeIsolated {
                guard let self, let server, self.listener === server, self.clients.count < 8,
                      let port = server.port?.rawValue, port != 0,
                      case let .hostPort(.ipv4(remote), _) = connection.endpoint else {
                    connection.cancel()
                    return
                }
                let peer = remote.rawValue.map(String.init).joined(separator: ".")
                guard interface.pairingScope(for: peer, restrictedTo: restrictedTo) != nil else {
                    connection.cancel()
                    onRejectedPeer()
                    return
                }
                let id = UUID()
                self.clients[id] = connection
                connection.start(queue: .main)
                DispatchQueue.main.asyncAfter(deadline: .now() + 5) { [weak self] in self?.close(id) }
                self.receive(id, buffer: Data()) { head in handle(peer, port, head) }
            }
        }
        server.start(queue: .main)
    }

    /// May be called inside the handler to consume the invitation before sending the last response.
    func finish() {
        listener?.cancel()
        listener = nil
    }

    func stop() {
        finish()
        clients.values.forEach { $0.cancel() }
        clients.removeAll()
    }

    deinit {
        listener?.cancel()
        clients.values.forEach { $0.cancel() }
    }

    private func close(_ id: UUID) {
        clients.removeValue(forKey: id)?.cancel()
    }

    private func receive(_ id: UUID, buffer: Data, reply: @escaping @MainActor @Sendable (Data) -> Data) {
        guard let connection = clients[id] else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: Self.maxHeadSize - buffer.count) {
            [weak self] data, _, complete, error in
            MainActor.assumeIsolated {
                guard let self, let connection = self.clients[id] else { return }
                guard self.listener != nil, error == nil, let data, !data.isEmpty else { return self.close(id) }
                var bytes = buffer
                bytes.append(data)
                let start = max(0, buffer.count - Self.delimiter.count + 1)
                guard let end = bytes.range(of: Self.delimiter, in: start..<bytes.count) else {
                    guard !complete, bytes.count < Self.maxHeadSize else { return self.close(id) }
                    return self.receive(id, buffer: bytes, reply: reply)
                }
                // Pairing only accepts bodyless requests. Never pipeline or forward trailing bytes.
                guard end.lowerBound > 0, end.upperBound == bytes.count else { return self.close(id) }
                let response = reply(bytes.prefix(end.lowerBound))
                guard self.clients[id] != nil else { return }
                connection.send(content: response, contentContext: .finalMessage, isComplete: true,
                                completion: .contentProcessed { [weak self] _ in
                    MainActor.assumeIsolated { self?.close(id) }
                })
            }
        }
    }
}
