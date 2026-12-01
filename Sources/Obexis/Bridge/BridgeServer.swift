import Foundation
import Network

typealias ConnectionID = Int

/// Loopback-only WebSocket server the Obexis Bridge extension connects to.
///
/// Binds to 127.0.0.1 and accepts handshakes only from `chrome-extension://`
/// origins, so web pages can't open a socket to it. All networking runs on a
/// private queue; decoded messages are delivered on the main actor in order.
final class BridgeServer: @unchecked Sendable {
    /// OBEXIS_PORT overrides it for side-by-side testing.
    static let port: UInt16 = ProcessInfo.processInfo.environment["OBEXIS_PORT"].flatMap(UInt16.init) ?? 47823

    enum Event: Sendable {
        case listening
        case failed(String)
        case connected(ConnectionID)
        case disconnected(ConnectionID)
        case message(ConnectionID, IncomingMessage)
    }

    private let queue = DispatchQueue(label: "app.obexis.bridge")
    private var listener: NWListener?
    private var connections: [ConnectionID: NWConnection] = [:]
    private var nextID: ConnectionID = 1
    private let onEvent: @MainActor (Event) -> Void

    init(onEvent: @escaping @MainActor (Event) -> Void) {
        self.onEvent = onEvent
    }

    func start() {
        queue.async { self.startListener() }
    }

    func send(_ command: OutgoingCommand, to id: ConnectionID? = nil) {
        let data = command.json
        queue.async {
            let targets = id.map { [self.connections[$0]].compactMap { $0 } } ?? Array(self.connections.values)
            for connection in targets {
                let metadata = NWProtocolWebSocket.Metadata(opcode: .text)
                let context = NWConnection.ContentContext(identifier: "command", metadata: [metadata])
                connection.send(content: data, contentContext: context, isComplete: true, completion: .idempotent)
            }
        }
    }

    // MARK: - Private (on `queue`)

    private func emit(_ event: Event) {
        let handler = onEvent
        DispatchQueue.main.async {
            MainActor.assumeIsolated { handler(event) }
        }
    }

    private func startListener() {
        let ws = NWProtocolWebSocket.Options()
        ws.autoReplyPing = true
        ws.maximumMessageSize = 64 * 1024 * 1024
        ws.setClientRequestHandler(queue) { _, headers in
            let origin = headers.first { $0.name.lowercased() == "origin" }?.value ?? ""
            let allowed = origin.hasPrefix("chrome-extension://")
            return NWProtocolWebSocket.Response(status: allowed ? .accept : .reject, subprotocol: nil, additionalHeaders: nil)
        }

        let parameters = NWParameters.tcp
        parameters.defaultProtocolStack.applicationProtocols.insert(ws, at: 0)
        parameters.allowLocalEndpointReuse = true
        parameters.requiredInterfaceType = .loopback
        parameters.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: NWEndpoint.Port(rawValue: Self.port)!)

        do {
            let listener = try NWListener(using: parameters)
            listener.stateUpdateHandler = { [weak self] state in
                guard let self else { return }
                switch state {
                case .ready:
                    self.emit(.listening)
                case .failed(let error):
                    self.emit(.failed("Can't listen on 127.0.0.1:\(Self.port) — \(error.localizedDescription). Is another copy of Obexis running?"))
                    listener.cancel()
                    self.queue.asyncAfter(deadline: .now() + 3) { self.startListener() }
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.accept(connection)
            }
            listener.start(queue: queue)
            self.listener = listener
        } catch {
            emit(.failed("Can't start the bridge: \(error.localizedDescription)"))
        }
    }

    private func accept(_ connection: NWConnection) {
        let id = nextID
        nextID += 1
        connections[id] = connection
        connection.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.emit(.connected(id))
            case .failed, .cancelled:
                if self.connections.removeValue(forKey: id) != nil {
                    self.emit(.disconnected(id))
                }
            default:
                break
            }
        }
        connection.start(queue: queue)
        receive(on: connection, id: id)
    }

    private func receive(on connection: NWConnection, id: ConnectionID) {
        connection.receiveMessage { [weak self] content, context, _, error in
            guard let self else { return }
            if error != nil {
                connection.cancel()
                return
            }
            if let metadata = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata {
                switch metadata.opcode {
                case .close:
                    connection.cancel()
                    return
                case .text, .binary:
                    if let content, let message = IncomingMessage.decode(content) {
                        self.emit(.message(id, message))
                    }
                default:
                    break
                }
            }
            self.receive(on: connection, id: id)
        }
    }
}
