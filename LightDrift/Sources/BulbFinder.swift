import Foundation
import Network

final class BulbFinder {
    private let queue = DispatchQueue(label: "com.lightdrift.finder")
    private var prefix = ""
    private var nextNumber = 1
    private var found: [String] = []
    private var isRunning = false
    private var completion: (([String]) -> Void)?

    private let batchSize = 30
    private let batchWait: TimeInterval = 0.8

    func start(prefix: String, completion: @escaping ([String]) -> Void) {
        isRunning = true
        self.prefix = prefix
        self.completion = completion
        found = []
        nextNumber = 1
        scanBatch()
    }

    func cancel() {
        isRunning = false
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

        queue.asyncAfter(deadline: .now() + batchWait) { [weak self] in
            guard let self = self else { return }
            for conn in batch {
                conn.cancel()
            }
            self.scanBatch()
        }
    }

    private func receive(on conn: NWConnection, host: String) {
        conn.receiveMessage { [weak self] data, _, _, error in
            guard let self = self else { return }
            if let data = data, !data.isEmpty, self.looksLikeBulb(data) {
                if !self.found.contains(host) {
                    self.found.append(host)
                }
            }
            if error == nil {
                self.receive(on: conn, host: host)
            }
        }
    }

    private func looksLikeBulb(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        return object["result"] != nil || object["method"] != nil
    }

    private func finish() {
        isRunning = false
        let addresses = found.sorted { left, right in
            left.compare(right, options: .numeric) == .orderedAscending
        }
        let done = completion
        completion = nil
        DispatchQueue.main.async {
            done?(addresses)
        }
    }
}
