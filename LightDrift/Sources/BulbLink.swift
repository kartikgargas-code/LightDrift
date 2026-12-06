import Foundation
import Network

final class BulbLink {
    private let queue = DispatchQueue(label: "com.lightdrift.bulb")
    private var connection: NWConnection?
    private var generation = 0
    private var host = ""
    private var isReady = false
    private var pending: Data?
    private let name: String

    var onResponse: ((Data) -> Void)?
    var onFailure: ((String) -> Void)?
    var onState: ((String) -> Void)?

    init(name: String) {
        self.name = name
    }

    func connect(to address: String, reason: String) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.host = address.trimmingCharacters(in: .whitespaces)
            self.pending = nil
            self.makeFreshConnection(reason: reason)
        }
    }

    func send(_ payload: Data) {
        queue.async { [weak self] in
            guard let self = self, !self.host.isEmpty else { return }
            guard self.isReady, let conn = self.connection else {
                self.pending = payload
                self.makeFreshConnection(reason: "send attempted while the connection was not ready")
                return
            }
            conn.send(content: payload, completion: .contentProcessed { _ in })
        }
    }

    func cancel() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.connection?.stateUpdateHandler = nil
            self.connection?.cancel()
            self.connection = nil
            self.pending = nil
            self.isReady = false
            self.generation += 1
        }
    }

    private func makeFreshConnection(reason: String) {
        if let old = connection {
            old.stateUpdateHandler = nil
            old.cancel()
            connection = nil
            logState("cancelled")
        }
        isReady = false
        generation += 1
        let gen = generation
        guard !host.isEmpty else { return }

        let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: 38899)!, using: .udp)
        connection = conn

        let address = host
        let label = name
        DispatchQueue.main.async {
            Log.line("\(label): fresh connection created (\(reason)) to \(address)")
        }

        conn.stateUpdateHandler = { [weak self] state in
            guard let self = self, gen == self.generation else { return }
            switch state {
            case .ready:
                self.isReady = true
                if let queued = self.pending {
                    self.pending = nil
                    conn.send(content: queued, completion: .contentProcessed { _ in })
                }
                self.logState("ready")
            case .failed(let error):
                self.isReady = false
                self.logState("failed: \(error.localizedDescription)")
            case .waiting(let error):
                self.isReady = false
                self.logState("waiting: \(error.localizedDescription)")
            case .cancelled:
                self.isReady = false
                self.logState("cancelled")
            case .setup:
                self.logState("setup")
            case .preparing:
                self.logState("preparing")
            @unknown default:
                self.logState("unknown")
            }
        }

        conn.start(queue: queue)
        receiveLoop(on: conn, generation: gen)
    }

    private func receiveLoop(on conn: NWConnection, generation gen: Int) {
        conn.receiveMessage { [weak self] data, _, _, error in
            guard let self = self, gen == self.generation else { return }
            if let data = data, !data.isEmpty {
                DispatchQueue.main.async {
                    self.onResponse?(data)
                }
            }
            if let error = error {
                self.report("receive failed: \(error.localizedDescription)")
            } else {
                self.receiveLoop(on: conn, generation: gen)
            }
        }
    }

    private func logState(_ state: String) {
        let label = name
        DispatchQueue.main.async {
            Log.line("\(label): connection \(state)")
            self.onState?(state)
        }
    }

    private func report(_ message: String) {
        let label = name
        DispatchQueue.main.async {
            self.onFailure?("\(label): \(message)")
        }
    }
}
