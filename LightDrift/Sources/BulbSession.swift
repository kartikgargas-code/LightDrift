import Combine
import Foundation

final class BulbSession: ObservableObject, Identifiable {
    let id: UUID
    @Published private(set) var device: BulbDevice
    @Published private(set) var isReachable = false
    @Published private(set) var statusText = "Not checked yet"
    @Published private(set) var lastHeardAt = Date()

    var onLost: ((BulbSession) -> Void)?
    var onBack: ((BulbSession) -> Void)?
    var onDeviceChanged: ((BulbDevice) -> Void)?

    private let wiz: BulbLink?
    private let yeelight: YeelightLink?
    private var timer: Timer?

    private var connectionReady = false
    private var probeOutstanding = false
    private var probeSentAt: Date?
    private var missedChecks = 0
    private var consecutiveMisses = 0
    private var lastProbeAt = Date()
    private let statusID = 1
    private var commandID = 1

    private var sceneRunning = false
    private var sceneStart: Date?
    private var paletteSignature = ""
    private var colors: [BulbColor] = []
    private var style: ColorStyle = .fade
    private var speed: Double = 10
    private var brightness: Double = 100
    private var solid = false
    private var solidSent = false
    private var lastYeelightIndex = -1
    private var lastYeelightBrightness = -1
    private var lastYeelightPulseAt = Date.distantPast
    private var lastYeelightChangeAt = Date.distantPast
    private var recentCommands: [Date] = []
    private var isStopped = false
    private var heldOff = false
    private var holdReported = false
    private var connectionWaitReported = false
    private var lastWizState = ""
    private var lastYeelightState = ""
    private var lastColorLogAt = Date.distantPast
    private var commandNames: [Int: String] = [:]

    var kind: BulbKind { device.kind }
    var address: String { device.address }
    var displayName: String { device.name }
    var mac: String? { device.mac }

    init(device: BulbDevice) {
        self.id = device.id
        self.device = device
        self.heldOff = device.isHeldOff
        if device.kind == .wiz {
            self.wiz = BulbLink(name: device.name)
            self.yeelight = nil
        } else {
            self.wiz = nil
            self.yeelight = YeelightLink(name: device.name)
        }

        wiz?.onResponse = { [weak self] data in
            self?.handleWizReply(data)
        }
        wiz?.onFailure = { [weak self] message in
            self?.log(message)
        }
        wiz?.onState = { [weak self] state in
            self?.handleState(state)
        }
        yeelight?.onReply = { [weak self] id, result, text in
            self?.handleYeelightReply(id: id, result: result, text: text)
        }
        yeelight?.onFailure = { [weak self] message in
            self?.log(message)
        }
        yeelight?.onState = { [weak self] state in
            self?.handleState(state)
        }
        wiz?.onSent = { [weak self] label, address in self?.commandSent(label, address: address) }
        yeelight?.onSent = { [weak self] label, address in self?.commandSent(label, address: address) }
        wiz?.onSkipped = { [weak self] label, reason in self?.commandSkipped(label, reason: reason) }
        yeelight?.onSkipped = { [weak self] label, reason in self?.commandSkipped(label, reason: reason) }

        connectFresh(reason: "app started")
        startTimer()
    }

    deinit {
        timer?.invalidate()
        wiz?.cancel()
        yeelight?.cancel()
    }

    // MARK: - Outside control

    func update(_ bulb: BulbDevice) {
        let incoming = bulb.address.trimmingCharacters(in: .whitespaces)
        let current = device.address.trimmingCharacters(in: .whitespaces)
        var merged = bulb
        if merged.mac == nil {
            merged.mac = device.mac
        }
        device = merged
        heldOff = merged.isHeldOff
        if incoming != current {
            log("address changed to \(incoming)")
            connectFresh(reason: "bulb address changed")
        }
    }

    func setScene(active: Bool, colors: [BulbColor], style: ColorStyle, speed: Double, brightness: Double, solid: Bool = false) {
        if active && heldOff && !holdReported {
            commandSkipped("color", reason: "bulb held off")
            holdReported = true
        }
        let active = active && !heldOff
        guard active else {
            if sceneRunning {
                sceneRunning = false
                sceneStart = nil
                solidSent = false
            }
            return
        }
        self.colors = colors
        if self.brightness != brightness || self.solid != solid { solidSent = false }
        self.brightness = brightness
        self.solid = solid
        let signature = colors.map { "\($0.redByte)-\($0.greenByte)-\($0.blueByte)" }.joined(separator: ",")
            + "|" + style.rawValue
            + "|" + String(speed)
        if signature != paletteSignature {
            solidSent = false
            lastColorLogAt = .distantPast
            paletteSignature = signature
            self.style = style
            self.speed = speed
            sceneStart = Date()
            lastYeelightIndex = -1
            lastYeelightBrightness = -1
            lastYeelightPulseAt = Date.distantPast
        }
        if !sceneRunning {
            sceneStart = Date()
            solidSent = false
            lastColorLogAt = .distantPast
            lastYeelightIndex = -1
            lastYeelightBrightness = -1
        }
        sceneRunning = true
    }

    func freshConnection(reason: String) {
        connectFresh(reason: reason)
    }

    func powerOff() {
        heldOff = true
        holdReported = false
        sceneRunning = false
        sceneStart = nil
        solidSent = false
        if device.kind == .wiz {
            wiz?.send(BulbCommand.off(), label: "off")
        } else {
            sendYeelight(["method": "set_power", "params": ["off", "smooth", 500]], label: "off")
        }
    }

    func releaseHold() { heldOff = false; holdReported = false }

    func powerOn() {
        releaseHold()
        if device.kind == .wiz {
            wiz?.send(BulbCommand.on(), label: "on")
        } else {
            sendYeelight(["method": "set_power", "params": ["on", "smooth", 500]], label: "on")
        }
    }

    func stop() {
        isStopped = true
        timer?.invalidate()
        timer = nil
        wiz?.cancel()
        yeelight?.cancel()
    }

    // MARK: - Loop

    private func startTimer() {
        let ticker = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.step()
        }
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
    }

    private func step() {
        guard !isStopped else { return }
        let now = Date()
        if device.kind == .wiz {
            checkWiz(now: now)
            if sceneRunning {
                tickWiz(now: now)
            }
        } else {
            checkYeelight(now: now)
            if sceneRunning {
                tickYeelight(now: now)
            }
        }
    }

    // MARK: - WiZ checks

    private func checkWiz(now: Date) {
        if probeOutstanding {
            guard let sent = probeSentAt else {
                probeOutstanding = false
                return
            }
            guard now.timeIntervalSince(sent) >= 2.0 else { return }

            probeOutstanding = false
            probeSentAt = nil
            missedChecks += 1
            consecutiveMisses += 1
            log("status check timed out after 2s (\(consecutiveMisses) in a row, \(missedChecks) since the last reply)")

            if missedChecks >= 4 {
                markLost(reason: "4 status checks got no reply")
            } else if consecutiveMisses >= 2 {
                connectFresh(reason: "\(consecutiveMisses) status checks in a row got no reply")
            }
            return
        }

        let due: Bool
        if !isReachable {
            due = now.timeIntervalSince(lastProbeAt) >= 3.0
        } else if sceneRunning {
            due = now.timeIntervalSince(lastHeardAt) >= 3.0
        } else {
            due = now.timeIntervalSince(lastProbeAt) >= 5.0
        }
        guard due else { return }

        if !connectionReady {
            connectFresh(reason: "connection was not ready before a status check")
            return
        }
        if !isReachable {
            connectFresh(reason: "bulb is lost, checking on a fresh connection")
            return
        }
        sendWizStatus()
    }

    private func sendWizStatus() {
        probeOutstanding = true
        probeSentAt = Date()
        lastProbeAt = Date()
        log("status check sent")
        wiz?.send(BulbCommand.getPilot())
    }

    private func handleWizReply(_ data: Data) {
        let reply = String(data: data, encoding: .utf8) ?? "unreadable reply"
        log("reply: \(String(reply.prefix(120)))")
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           object["method"] as? String == "getPilot",
           let result = object["result"] as? [String: Any] {
            let state = "state \(result["state"] ?? "?") r \(result["r"] ?? "?") g \(result["g"] ?? "?") b \(result["b"] ?? "?") dimming \(result["dimming"] ?? "?")"
            if state != lastWizState { lastWizState = state; log(state) }
        }
        captureMac(from: data)
        noteHeard()
    }

    private func captureMac(from data: Data) {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        guard let result = object["result"] as? [String: Any] else { return }
        guard let mac = result["mac"] as? String, !mac.isEmpty else { return }
        guard mac.lowercased() != (device.mac ?? "").lowercased() else { return }
        device.mac = mac
        log("remembered its MAC address")
        onDeviceChanged?(device)
    }

    // MARK: - Yeelight checks

    private func checkYeelight(now: Date) {
        if probeOutstanding {
            guard let sent = probeSentAt else {
                probeOutstanding = false
                return
            }
            guard now.timeIntervalSince(sent) >= 2.0 else { return }

            probeOutstanding = false
            probeSentAt = nil
            missedChecks += 1
            consecutiveMisses += 1
            log("status check timed out after 2s (\(consecutiveMisses) in a row)")

            if missedChecks >= 3 {
                markLost(reason: "3 status checks got no reply")
            } else if consecutiveMisses >= 2 {
                connectFresh(reason: "\(consecutiveMisses) status checks in a row got no reply")
            }
            return
        }

        guard now.timeIntervalSince(lastProbeAt) >= 5.0 else { return }

        if !connectionReady {
            connectFresh(reason: "connection was not ready before a status check")
            return
        }
        if !isReachable {
            connectFresh(reason: "bulb is lost, checking on a fresh connection")
            return
        }
        sendYeelightStatus()
    }

    private func sendYeelightStatus() {
        probeOutstanding = true
        probeSentAt = Date()
        lastProbeAt = Date()
        log("status check sent")
        noteCommand()
        yeelight?.send(["id": statusID, "method": "get_prop", "params": ["power", "rgb", "bright"]])
    }

    private func handleYeelightReply(id: Int, result: Any?, text: String) {
        log("\(id == statusID ? "status" : commandNames.removeValue(forKey: id) ?? "command") reply: \(String(text.prefix(120)))")
        if id == statusID, let values = result as? [String], values.count >= 3 {
            let state = "power \(values[0]) rgb \(values[1]) bright \(values[2])"
            if state != lastYeelightState { lastYeelightState = state; log(state) }
        }
        noteHeard()
    }

    // MARK: - Shared connection state

    private func handleState(_ state: String) {
        connectionReady = state == "ready"
        if connectionReady { connectionWaitReported = false }
        if connectionReady && !probeOutstanding {
            if device.kind == .wiz {
                sendWizStatus()
            } else {
                sendYeelightStatus()
            }
        }
    }

    private func noteHeard() {
        let wasReachable = isReachable
        let missed = missedChecks
        probeOutstanding = false
        probeSentAt = nil
        missedChecks = 0
        consecutiveMisses = 0
        lastHeardAt = Date()
        isReachable = true
        statusText = "Answering"
        if !wasReachable {
            log("bulb back after \(missed) missed checks")
            onBack?(self)
        }
    }

    private func markLost(reason: String) {
        guard isReachable else { return }
        isReachable = false
        statusText = "Not answering, waiting"
        log("bulb lost (\(reason))")
        connectFresh(reason: "bulb was declared lost")
        onLost?(self)
    }

    private func connectFresh(reason: String) {
        connectionReady = false
        connectionWaitReported = false
        solidSent = false
        lastColorLogAt = .distantPast
        probeOutstanding = false
        probeSentAt = nil
        consecutiveMisses = 0
        lastProbeAt = Date()
        guard !device.address.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        log("fresh connection needed: \(reason)")
        if device.kind == .wiz {
            wiz?.connect(to: device.address, reason: reason)
        } else {
            yeelight?.connect(to: device.address, reason: reason)
        }
    }

    // MARK: - Driving the bulb

    private func tickWiz(now: Date) {
        guard !heldOff else { return }
        guard !solid || !solidSent else { return }
        guard canDriveScene() else { return }
        guard let start = sceneStart else { return }
        let elapsed = now.timeIntervalSince(start)
        guard let frame = ColorEngine.frame(
            colors: colors,
            style: style,
            speed: speed,
            brightness: brightness,
            elapsed: elapsed
        ) else { return }
        let color = "color \(frame.red),\(frame.green),\(frame.blue) brightness \(frame.dimming)"
        let label = now.timeIntervalSince(lastColorLogAt) >= 2 ? color : "scene update"
        if label != "scene update" { lastColorLogAt = now }
        wiz?.send(BulbCommand.setPilot(frame), label: label)
        if solid { solidSent = true }
    }

    private func tickYeelight(now: Date) {
        guard !heldOff else { return }
        guard canDriveScene() else { return }
        guard let start = sceneStart, !colors.isEmpty else { return }
        guard now.timeIntervalSince(lastYeelightChangeAt) >= 1.5 else { return }
        let elapsed = now.timeIntervalSince(start)
        let secondsPerColor = max(2, min(60, speed))
        let position = elapsed / secondsPerColor
        let index = colors.count == 1 ? 0 : Int(floor(position)) % colors.count
        let progress = position - floor(position)

        if style == .pulse {
            guard now.timeIntervalSince(lastYeelightPulseAt) >= 1.5 else { return }
            lastYeelightPulseAt = now
            if index != lastYeelightIndex {
                if sendYeelightColor(colors[index]) { lastYeelightIndex = index }
                return
            }
            let factor = 0.15 + 0.85 * sin(Double.pi * progress)
            let dim = max(10, min(100, Int((brightness * factor).rounded())))
            guard dim != lastYeelightBrightness else { return }
            if sendYeelightBrightness(dim) { lastYeelightBrightness = dim }
            return
        }

        if index != lastYeelightIndex {
            if sendYeelightColor(colors[index]) { lastYeelightIndex = index }
            return
        }

        let wanted = Int(max(10, min(100, brightness)).rounded())
        if wanted != lastYeelightBrightness {
            if sendYeelightBrightness(wanted) { lastYeelightBrightness = wanted }
        }
    }

    private func sendYeelightColor(_ color: BulbColor) -> Bool {
        guard canSendColor() else { commandSkipped("color", reason: "Yeelight command limit"); return false }
        let value = color.redByte * 65536 + color.greenByte * 256 + color.blueByte
        let milliseconds = max(500, Int(max(2, min(60, speed)) * 1000))
        let effect = style == .fade ? "smooth" : "sudden"
        let duration = style == .fade ? milliseconds : 0
        sendYeelight([
            "method": "set_rgb",
            "params": [value, effect, duration]
        ], label: "color \(color.redByte),\(color.greenByte),\(color.blueByte)")
        lastYeelightChangeAt = Date()
        return true
    }

    private func sendYeelightBrightness(_ dim: Int) -> Bool {
        guard canSendColor() else { commandSkipped("brightness", reason: "Yeelight command limit"); return false }
        sendYeelight([
            "method": "set_bright",
            "params": [max(1, min(100, dim)), "smooth", 500]
        ], label: "brightness \(dim)")
        lastYeelightChangeAt = Date()
        return true
    }

    private func canSendColor() -> Bool {
        let now = Date()
        recentCommands = recentCommands.filter { now.timeIntervalSince($0) < 60 }
        return recentCommands.count < 28
    }

    private func noteCommand() {
        recentCommands.append(Date())
    }

    private func nextCommandID() -> Int {
        commandID += 1
        if commandID > 100000 {
            commandID = 1
        }
        return commandID
    }

    private func sendYeelight(_ command: [String: Any], label: String) {
        let id = nextCommandID()
        var payload = command
        payload["id"] = id
        commandNames[id] = label
        noteCommand()
        yeelight?.send(payload, label: label)
    }

    private func commandSent(_ label: String, address: String) {
        if label != "scene update" && label != "status" { log("sent \(label) to \(address)") }
    }

    private func commandSkipped(_ label: String, reason: String) {
        log("\(label) not sent: \(reason)")
    }

    private func canDriveScene() -> Bool {
        guard isReachable, connectionReady else {
            if !connectionWaitReported {
                commandSkipped("color", reason: connectionReady ? "bulb not answering" : "connection not ready")
                connectionWaitReported = true
            }
            return false
        }
        connectionWaitReported = false
        return true
    }

    private func log(_ message: String) {
        Log.line("\(device.name): \(message)")
    }
}
