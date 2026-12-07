import Foundation
import Network

/// One WiZ connection that behaves like the address scan: it is built once, kept alive,
/// and only replaced after it has been alive for at least 5 seconds.
final class BulbLink {
    private let queue = DispatchQueue(label: "com.lightdrift.bulb")
    private var connection: NWConnection?
    private var generation = 0
    private var host = ""
    private var isReady = false
    private var pending: [(Data, String)] = []
    private let name: String

    private var connectionState = "none"
    private var connectionStartedAt: Date?
    private var lastFreshAt = Date.distantPast
    private let minimumConnectionAge: TimeInterval = 5
    private let minimumFreshGap: TimeInterval = 5

    var onResponse: ((Data) -> Void)?
    var onFailure: ((String) -> Void)?
    var onState: ((String) -> Void)?
    var onSent: ((String, String) -> Void)?
    var onSkipped: ((String, String) -> Void)?

    init(name: String) {
        self.name = name
    }

    func connect(to address: String, reason: String) {
        queue.async { [weak self] in
            guard let self = self else { return }
            let clean = address.trimmingCharacters(in: .whitespaces)
            let addressChanged = clean != self.host
            self.host = clean
            if addressChanged {
                self.discardPending(reason: "the bulb address changed")
            }
            self.makeFreshConnection(reason: reason, force: addressChanged)
        }
    }

    func send(_ payload: Data, label: String = "status") {
        queue.async { [weak self] in
            guard let self = self else { return }
            guard !self.host.isEmpty else { self.skip(label, reason: "no target address"); return }
            if label == "off" { self.discardPending(reason: "bulb held off") }
            guard self.isReady, let conn = self.connection else {
                self.pending.append((payload, label))
                if self.connection == nil { self.makeFreshConnection(reason: "queued command needs a connection") }
                return
            }
            conn.send(content: payload, completion: .contentProcessed { _ in })
            self.sent(label)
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
            self.connectionState = "cancelled"
            self.connectionStartedAt = nil
            self.generation += 1
        }
    }

    /// A new connection is only built when the current one has had at least 5 seconds to settle.
    private func makeFreshConnection(reason: String, force: Bool = false) {
        let now = Date()
        if !force, connection != nil {
            let freshAge = now.timeIntervalSince(lastFreshAt)
            if freshAge < minimumFreshGap {
                logState("kept its connection, a new one was made \(String(format: "%.1f", freshAge))s ago (\(reason))")
                return
            }
            if !isReady, let started = connectionStartedAt {
                let age = now.timeIntervalSince(started)
                if age < minimumConnectionAge {
                    logState("kept the \(connectionState) connection, only \(String(format: "%.1f", age))s old (\(reason))")
                    return
                }
            }
        }

        if let old = connection {
            old.stateUpdateHandler = nil
            old.cancel()
            connection = nil
            logState("cancelled")
        }
        isReady = false
        connectionState = "setup"
        generation += 1
        let gen = generation
        guard !host.isEmpty else { return }

        let conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: 38899)!, using: .udp)
        connection = conn
        connectionStartedAt = now
        lastFreshAt = now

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
                self.connectionState = "ready"
                let queued = self.pending
                self.pending = []
                for (payload, label) in queued {
                    conn.send(content: payload, completion: .contentProcessed { _ in })
                    self.sent(label)
                }
                self.logState("ready")
            case .failed(let error):
                self.isReady = false
                self.connectionState = "failed"
                self.logState("failed: \(error.localizedDescription)")
            case .waiting(let error):
                self.isReady = false
                self.connectionState = "waiting"
                self.logState("waiting: \(error.localizedDescription)")
                self.logPath(conn)
            case .cancelled:
                self.isReady = false
                self.connectionState = "cancelled"
                self.logState("cancelled")
            case .setup:
                self.connectionState = "setup"
                self.logState("setup")
            case .preparing:
                self.connectionState = "preparing"
                self.logState("preparing")
            @unknown default:
                self.logState("unknown")
            }
        }

        conn.start(queue: queue)
        receiveLoop(on: conn, generation: gen)
    }

    /// The waiting connection's own view of the network: whether it is satisfied, and which interfaces it can use.
    private func logPath(_ conn: NWConnection) {
        guard let path = conn.currentPath else {
            logState("path unknown")
            return
        }
        let status = path.status == .satisfied ? "satisfied" : "not satisfied"
        let kinds = path.availableInterfaces.map { BulbLink.name(for: $0.type) }
        let list = kinds.isEmpty ? "none" : kinds.joined(separator: ", ")
        logState("path \(status), interfaces: \(list), expensive: \(path.isExpensive ? "yes" : "no")")
    }

    private static func name(for type: NWInterface.InterfaceType) -> String {
        switch type {
        case .wifi:
            return "wifi"
        case .cellular:
            return "cellular"
        case .wiredEthernet:
            return "ethernet"
        case .loopback:
            return "loopback"
        case .other:
            return "other"
        @unknown default:
            return "unknown"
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

    private func sent(_ label: String) {
        let address = host
        DispatchQueue.main.async { self.onSent?(label, address) }
    }

    private func skip(_ label: String, reason: String) {
        DispatchQueue.main.async { self.onSkipped?(label, reason) }
    }

    private func discardPending(reason: String) {
        for (_, label) in pending { skip(label, reason: reason) }
        pending = []
    }
}
