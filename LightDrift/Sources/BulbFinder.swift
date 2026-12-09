import Foundation
import Network

struct WiZFound: Identifiable, Equatable {
    let address: String
    let mac: String?

    var id: String { address }
}

final class BulbFinder {
    private let queue = DispatchQueue(label: "com.lightdrift.finder")
    private var prefix = ""
    private var nextNumber = 1
    private var found: [WiZFound] = []
    private var isRunning = false
    private var activeConnections: [NWConnection] = []
    private var completion: (([WiZFound]) -> Void)?

    private let batchSize = 30
    private let batchWait: TimeInterval = 0.8

    func start(prefix: String, completion: @escaping ([WiZFound]) -> Void) {
        isRunning = true
        self.prefix = prefix
        self.completion = completion
        found = []
        nextNumber = 1
        scanBatch()
    }

    func cancel() {
        isRunning = false
        queue.async { [weak self] in
            guard let self = self else { return }
            for connection in self.activeConnections {
                connection.stateUpdateHandler = nil
                connection.cancel()
            }
            self.activeConnections.removeAll()
        }
    }

    private func scanBatch() {
        guard isRunning else {
            finish()
            return
        }
        guard nextNumber <= 254 else {
            finish()
            return
        }

        var batch: [NWConnection] = []
        let end = min(254, nextNumber + batchSize - 1)
        for number in nextNumber...end {
            let host = "\(prefix).\(number)"
            let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: 38899)!, using: .udp)
            conn.stateUpdateHandler = { state in
                if case .ready = state {
                    conn.send(content: BulbCommand.getPilot(), completion: .contentProcessed { _ in })
                }
            }
            conn.start(queue: queue)
            receive(on: conn, host: host)
            batch.append(conn)
        }
        nextNumber = end + 1
        activeConnections = batch

        queue.asyncAfter(deadline: .now() + batchWait) { [weak self] in
            guard let self = self else { return }
            for conn in batch {
                conn.stateUpdateHandler = nil
                conn.cancel()
            }
            self.activeConnections.removeAll()
            self.scanBatch()
        }
    }

    private func receive(on conn: NWConnection, host: String) {
        conn.receiveMessage { [weak self] data, _, _, error in
            guard let self = self else { return }
            if let data = data, !data.isEmpty, let bulb = self.details(from: data, host: host) {
                if !self.found.contains(where: { $0.address == host }) {
                    self.found.append(bulb)
                    Log.line("\(host) answered, MAC \(bulb.mac ?? "unknown")")
                }
            }
            if error == nil {
                self.receive(on: conn, host: host)
            }
        }
    }

    private func details(from data: Data, host: String) -> WiZFound? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        guard let result = object["result"] as? [String: Any] else { return nil }
        return WiZFound(address: host, mac: result["mac"] as? String)
    }

    private func finish() {
        isRunning = false
        let bulbs = found.sorted { left, right in
            left.address.compare(right.address, options: .numeric) == .orderedAscending
        }
        let done = completion
        completion = nil
        DispatchQueue.main.async {
            done?(bulbs)
        }
    }
}
