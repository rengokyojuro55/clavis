import Foundation
import Network

/// Una connessione TLS letta a righe. Chi la possiede la usa per una sola operazione alla volta.
final class MailSocket: MailTransport, @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "lettera.socket")
    private var buffer = Data()
    /// Secondi di attesa per ogni risposta.
    var timeout: Double = 20

    private final class Once: @unchecked Sendable {
        // Usata solo dalla coda seriale della connessione.
        private var done = false
        func claim() -> Bool {
            if done { return false }
            done = true
            return true
        }
    }

    init(host: String, port: UInt16) {
        let tcp = NWProtocolTCP.Options()
        tcp.connectionTimeout = 12
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 20
        tcp.keepaliveInterval = 5
        tcp.keepaliveCount = 3
        connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: NWEndpoint.Port(rawValue: port)!,
            using: NWParameters(tls: NWProtocolTLS.Options(), tcp: tcp)
        )
    }

    deinit {
        connection.cancel()
    }

    func open() async throws {
        let connection = self.connection
        let queue = self.queue
        let timer = DispatchWorkItem { connection.cancel() }
        queue.asyncAfter(deadline: .now() + 15, execute: timer)
        defer { timer.cancel() }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            let once = Once()
            connection.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    if once.claim() { continuation.resume() }
                // In attesa di rete non è un errore: ci pensa il limite di tempo.
                case .failed, .cancelled:
                    if once.claim() {
                        continuation.resume(throwing: MailError.network)
                        connection.cancel()
                    }
                default:
                    break
                }
            }
            connection.start(queue: queue)
        }
        connection.stateUpdateHandler = nil
    }

    func close() {
        connection.cancel()
    }

    func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: data, completion: .contentProcessed { error in
                if error == nil {
                    continuation.resume()
                } else {
                    continuation.resume(throwing: MailError.network)
                }
            })
        }
    }

    /// Qui la connessione è già sicura dall'inizio.
    func startTLS() async throws { }

    /// Una riga senza il CRLF finale.
    func readLine() async throws -> Data {
        while true {
            if let newline = buffer.firstIndex(of: 10) {
                var line = Data(buffer[buffer.startIndex..<newline])
                buffer = Data(buffer[buffer.index(after: newline)...])
                if line.last == 13 { line.removeLast() }
                return line
            }
            try await receiveMore()
        }
    }

    func read(count: Int) async throws -> Data {
        while buffer.count < count {
            try await receiveMore()
        }
        let result = Data(buffer.prefix(count))
        buffer = Data(buffer.dropFirst(count))
        return result
    }

    private func receiveMore() async throws {
        let connection = self.connection
        let queue = self.queue
        let timeout = self.timeout
        let chunk = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
            let timer = DispatchWorkItem { connection.cancel() }
            queue.asyncAfter(deadline: .now() + timeout, execute: timer)
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, _, _ in
                timer.cancel()
                if let data = data, !data.isEmpty {
                    continuation.resume(returning: data)
                } else {
                    continuation.resume(throwing: MailError.network)
                }
            }
        }
        buffer.append(chunk)
    }
}
