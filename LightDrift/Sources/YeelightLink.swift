import Foundation
import Network

final class YeelightLink {
    private let queue = DispatchQueue(label: "com.lightdrift.yeelight")
    private var connection: NWConnection?
    private var generation = 0
    private var host = ""
    private var isReady = false
    private var buffer = Data()
    private var pending: [(Data, String)] = []
    private let name: String
    private var lastUnmatchedLoggedAt = Date.distantPast

    var onReply: ((Int, Any?, String) -> Void)?
    var onProps: (([String: Any]) -> Void)?
    var onState: ((String) -> Void)?
    var onFailure: ((String) -> Void)?
    var onSent: ((String, String) -> Void)?
    var onSkipped: ((String, String) -> Void)?
    var onWrote: ((String) -> Void)?

    init(name: String) {
        self.name = name
    }

    func connect(to address: String, reason: String) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.host = address.trimmingCharacters(in: .whitespaces)
            self.buffer = Data()
            self.discardPending(reason: "connection replaced")
            self.makeFreshConnection(reason: reason)
        }
    }

    func send(_ object: [String: Any], label: String = "status") {
        guard let payload = try? JSONSerialization.data(withJSONObject: object) else {
            skip(label, reason: "command could not be prepared")
            return
        }
        queue.async { [weak self] in
            guard let self = self else { return }
            guard !self.host.isEmpty else { self.skip(label, reason: "no target address"); return }
            if label == "off" {
                let kept = self.pending.filter { $0.1 == "stop flow" }
                for (_, name) in self.pending where name != "stop flow" {
                    self.skip(name, reason: "bulb held off")
                }
                self.pending = kept
            }
            guard self.isReady, let conn = self.connection else {
                self.pending.append((payload, label))
                if self.connection == nil { self.makeFreshConnection(reason: "queued command needs a connection") }
                return
            }
            var message = payload
            message.append(contentsOf: [0x0d, 0x0a])
            conn.send(content: message, completion: .contentProcessed { _ in })
            self.sent(label)
            self.wrote(label)
        }
    }

    func cancel() {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.connection?.stateUpdateHandler = nil
            self.connection?.cancel()
            self.connection = nil
            self.discardPending(reason: "connection cancelled")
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
        buffer = Data()
        generation += 1
        let gen = generation
        guard !host.isEmpty else { return }

        let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: 55443)!, using: .tcp)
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
                let queued = self.pending
                self.pending = []
                for (payload, label) in queued {
                    var message = payload
                    message.append(contentsOf: [0x0d, 0x0a])
                    conn.send(content: message, completion: .contentProcessed { _ in })
                    self.sent(label)
                    self.wrote(label)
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
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self = self, gen == self.generation else { return }
            if let data = data, !data.isEmpty {
                self.buffer.append(data)
                self.deliverLines()
            }
            if let error = error {
                self.report("receive failed: \(error.localizedDescription)")
                return
            }
            if isComplete {
                self.report("connection closed by the bulb")
                return
            }
            self.receiveLoop(on: conn, generation: gen)
        }
    }

    private func deliverLines() {
        while let index = buffer.firstIndex(of: 0x0a) {
            var line = buffer.subdata(in: 0..<index)
            buffer.removeSubrange(0...index)
            if line.last == 0x0d {
                line.removeLast()
            }
            handle(line: line)
        }
    }

    private func handle(line: Data) {
        guard !line.isEmpty else { return }
        let text = String(data: line, encoding: .utf8) ?? "unreadable line"
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else {
            logUnmatched(text)
            return
        }
        if let method = object["method"] as? String {
            if method == "props", let params = object["params"] as? [String: Any] {
                DispatchQueue.main.async {
                    self.onProps?(params)
                }
            } else {
                logUnmatched(text)
            }
            return
        }
        guard let id = object["id"] as? Int else {
            logUnmatched(text)
            return
        }
        let result = object["result"] ?? object["error"]
        DispatchQueue.main.async {
            self.onReply?(id, result, text)
        }
    }

    private func logUnmatched(_ text: String) {
        guard Date().timeIntervalSince(lastUnmatchedLoggedAt) >= 1 else { return }
        lastUnmatchedLoggedAt = Date()
        let label = name
        let short = String(text.prefix(120))
        DispatchQueue.main.async {
            Log.line("\(label): line not matched to a command: \(short)")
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

    private func sent(_ label: String) {
        let address = host
        DispatchQueue.main.async { self.onSent?(label, address) }
    }

    private func skip(_ label: String, reason: String) {
        DispatchQueue.main.async { self.onSkipped?(label, reason) }
    }

    private func wrote(_ label: String) {
        DispatchQueue.main.async { self.onWrote?(label) }
    }

    private func discardPending(reason: String) {
        for (_, label) in pending { skip(label, reason: reason) }
        pending = []
    }
}

final class YeelightFinder {
    private let queue = DispatchQueue(label: "com.lightdrift.yeelightfinder")
    private var prefix = ""
    private var nextNumber = 1
    private var found: [String] = []
    private var isRunning = false
    private var activeConnections: [NWConnection] = []
    private var completion: (([String]) -> Void)?

    private let batchSize = 32
    private let batchWait: TimeInterval = 1.0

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
            let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: 55443)!, using: .tcp)
            conn.stateUpdateHandler = { [weak self] state in
                guard let self = self else { return }
                if case .ready = state {
                    if !self.found.contains(host) {
                        self.found.append(host)
                    }
                    conn.cancel()
                }
            }
            conn.start(queue: queue)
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
