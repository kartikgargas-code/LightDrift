import Foundation
import Network

final class BulbLink {
    private let queue = DispatchQueue(label: "com.lightdrift.bulb")
    private var connection: NWConnection?
    private var generation = 0

    var onResponse: ((Data) -> Void)?
    var onFailure: ((String) -> Void)?
    var onState: ((String) -> Void)?

    func connect(to host: String) {
        queue.async { [weak self] in
            guard let self = self else { return }
            if self.connection != nil {
                self.logState("cancelled")
            }
            self.connection?.cancel()
            self.connection = nil
            self.generation += 1
            let gen = self.generation

            let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: 38899)!, using: .udp)
            self.connection = conn

            conn.stateUpdateHandler = { [weak self] state in
                guard let self = self, gen == self.generation else { return }
                switch state {
                case .ready:
                    self.logState("ready")
                    Log.line("Status request sent (connection ready)")
                    conn.send(content: BulbCommand.getPilot(), completion: .contentProcessed { _ in })
                case .failed(let error):
                    self.logState("failed: \(error.localizedDescription)")
                case .waiting(let error):
                    self.logState("waiting: \(error.localizedDescription)")
                case .cancelled:
                    self.logState("cancelled")
                case .setup:
                    self.logState("setup")
                case .preparing:
                    self.logState("preparing")
                @unknown default:
                    self.logState("unknown")
                }
            }

            conn.start(queue: self.queue)
            self.receiveLoop(on: conn, generation: gen)
        }
    }

    func send(_ payload: Data) {
        queue.async { [weak self] in
            guard let self = self, let conn = self.connection else { return }
            conn.send(content: payload, completion: .contentProcessed { _ in })
        }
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
                self.report("bulb receive failed: \(error.localizedDescription)")
            } else {
                self.receiveLoop(on: conn, generation: gen)
            }
        }
    }

    private func logState(_ state: String) {
        DispatchQueue.main.async {
            Log.line("Bulb connection \(state)")
            self.onState?(state)
        }
    }

    private func report(_ message: String) {
        DispatchQueue.main.async {
            self.onFailure?(message)
        }
    }
}
