import Foundation
import Network

final class BulbLink {
    private let queue = DispatchQueue(label: "com.lightdrift.bulb")
    private var connection: NWConnection?

    var onResponse: ((Data) -> Void)?
    var onFailure: ((String) -> Void)?

    func connect(to host: String) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.connection?.cancel()

            let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: 38899)!, using: .udp)
            self.connection = conn

            conn.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                switch state {
                case .ready:
                    conn.send(content: BulbCommand.getPilot(), completion: .contentProcessed { _ in })
                case .failed(let error):
                    self.report("bulb connection failed: \(error.localizedDescription)")
                case .waiting(let error):
                    self.report("bulb connection waiting: \(error.localizedDescription)")
                default:
                    break
                }
            }

            conn.start(queue: self.queue)
            self.receiveLoop(on: conn)
        }
    }

    func send(_ payload: Data) {
        queue.async { [weak self] in
            guard let self = self, let conn = self.connection else { return }
            conn.send(content: payload, completion: .contentProcessed { _ in })
        }
    }

    private func receiveLoop(on conn: NWConnection) {
        conn.receiveMessage { [weak self] data, _, _, error in
            guard let self = self else { return }
            if let data = data, !data.isEmpty {
                DispatchQueue.main.async {
                    self.onResponse?(data)
                }
            }
            if error == nil {
                self.receiveLoop(on: conn)
            }
        }
    }

    private func report(_ message: String) {
        DispatchQueue.main.async {
            self.onFailure?(message)
        }
    }
}
