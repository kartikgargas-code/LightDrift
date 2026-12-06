import Combine
import Foundation

final class BulbSession: ObservableObject, Identifiable {
    let id: UUID
    @Published private(set) var device: BulbDevice
    @Published private(set) var isReachable = false
    @Published private(set) var statusText = "Not checked yet"
    @Published private(set) var lastHeardAt = Date()
    @Published private(set) var actualPower: Bool? = nil
    @Published private(set) var intendedPower: Bool? = nil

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
    private var flowActive = false
    private var flowUnsupported = false
    private var flowWork: DispatchWorkItem?
    private var flowStartReplyID: Int?
    private var recentCommands: [Date] = []
    private var isStopped = false
    private var heldOff = false
    private var holdReported = false
    private var connectionWaitReported = false
    private var lastWizState = ""
    private var lastYeelightState = ""
    private var lastColorLogAt = Date.distantPast
    private var commandNames: [Int: String] = [:]
    private var powerIntentAt: Date?

    var kind: BulbKind { device.kind }
    var address: String { device.address }
    var displayName: String { device.name }
    var mac: String? { device.mac }
    var displayedPower: Bool? { isReachable ? (intendedPower ?? actualPower) : nil }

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
        flowWork?.cancel()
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

    func setScene(active: Bool, colors: [BulbColor], style: ColorStyle, speed: Double, brightness: Double, solid: Bool = false, clockStart: Date) {
        if active && heldOff && !holdReported {
            commandSkipped("color", reason: "bulb held off")
            holdReported = true
        }
        let active = active && !heldOff
        guard active else {
            if sceneRunning {
                stopFlow()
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
            + "|" + String(brightness)
        let flowChanged = signature != paletteSignature || !sceneRunning
        if signature != paletteSignature {
            solidSent = false
            lastColorLogAt = .distantPast
            paletteSignature = signature
            self.style = style
            self.speed = speed
            sceneStart = clockStart
            lastYeelightIndex = -1
            lastYeelightBrightness = -1
            lastYeelightPulseAt = Date.distantPast
        }
        if !sceneRunning {
            sceneStart = clockStart
            solidSent = false
            lastColorLogAt = .distantPast
            lastYeelightIndex = -1
            lastYeelightBrightness = -1
        }
        sceneRunning = true
        sceneStart = clockStart
        if device.kind == .yeelight && flowChanged && !flowUnsupported { scheduleFlow() }
    }

    func freshConnection(reason: String) {
        connectFresh(reason: reason)
    }

    func powerOff() {
        intendedPower = false
        powerIntentAt = Date()
        lastProbeAt = .distantPast
        heldOff = true
        holdReported = false
        sceneRunning = false
        sceneStart = nil
        solidSent = false
        if device.kind == .wiz {
            wiz?.send(BulbCommand.off(), label: "off")
        } else {
            stopFlow(force: true)
            sendYeelight(["method": "set_power", "params": ["off", "smooth", 500]], label: "off")
        }
    }

    func releaseHold() { heldOff = false; holdReported = false }

    func powerOn() {
        intendedPower = true
        powerIntentAt = Date()
        lastProbeAt = .distantPast
        releaseHold()
        if device.kind == .wiz {
            wiz?.send(BulbCommand.on(), label: "on")
        } else {
            sendYeelight(["method": "set_power", "params": ["on", "smooth", 500]], label: "on")
        }
    }

    func stop() {
        isStopped = true
        stopFlow()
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
        let reply = String(decoding: data, as: UTF8.self)
        log("reply: \(String(reply.prefix(120)))")
        if let object = wizObject(from: data),
           let result = object["result"] as? [String: Any] {
            if result["state"] != nil {
                let state = "state \(result["state"] ?? "?") r \(result["r"] ?? "?") g \(result["g"] ?? "?") b \(result["b"] ?? "?") dimming \(result["dimming"] ?? "?")"
                if state != lastWizState { lastWizState = state; log(state) }
                let method = object["method"] as? String
                if method == "getPilot" || (method == nil && probeOutstanding) {
                    if let power = result["state"] as? Bool { recordActualPower(power) }
                }
            }
            captureMac(from: object)
        }
        noteHeard()
    }

    private func wizObject(from data: Data) -> [String: Any]? {
        guard let first = data.firstIndex(of: 0x7b), let last = data.lastIndex(of: 0x7d), first <= last else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data.subdata(in: first..<(last + 1))) else { return nil }
        return object as? [String: Any]
    }

    private func captureMac(from object: [String: Any]) {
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
        let isFlowReply = id == flowStartReplyID
        let name = id == statusID ? "status" : commandNames.removeValue(forKey: id) ?? "command"
        log("\(name) reply: \(isFlowReply ? text : String(text.prefix(120)))")
        if isFlowReply {
            flowStartReplyID = nil
            if text.contains("\"error\"") {
                flowActive = false
                flowUnsupported = true
                lastYeelightIndex = -1
                lastYeelightBrightness = -1
                lastYeelightChangeAt = .distantPast
                log("flow rejected; using slower color changes")
            }
        }
        if id == statusID, let values = result as? [String], values.count >= 3 {
            let state = "power \(values[0]) rgb \(values[1]) bright \(values[2])"
            if state != lastYeelightState { lastYeelightState = state; log(state) }
            if values[0] == "on" { recordActualPower(true) }
            if values[0] == "off" { recordActualPower(false) }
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
        if connectionReady && device.kind == .yeelight && sceneRunning && !flowUnsupported { scheduleFlow() }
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
            if device.kind == .yeelight && sceneRunning && !flowUnsupported { scheduleFlow() }
        }
    }

    private func recordActualPower(_ power: Bool) {
        actualPower = power
        if let intentAt = powerIntentAt, lastProbeAt >= intentAt {
            intendedPower = nil
            powerIntentAt = nil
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
        if device.kind == .yeelight {
            flowWork?.cancel()
            flowWork = nil
            flowActive = false
            flowStartReplyID = nil
        }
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
        guard flowUnsupported else { return }
        guard !heldOff else { return }
        guard canDriveScene() else { return }
        guard let start = sceneStart, !colors.isEmpty else { return }
        guard now.timeIntervalSince(lastYeelightChangeAt) >= 1.5 else { return }
        let elapsed = now.timeIntervalSince(start)
        let secondsPerColor = max(3, min(60, speed))
        let position = elapsed / secondsPerColor
        let index = colors.count == 1 ? 0 : Int(floor(position)) % colors.count

        if index != lastYeelightIndex {
            if sendYeelightColor(colors[index]) { lastYeelightIndex = index }
            return
        }

        let wanted = Int(max(10, min(100, brightness)).rounded())
        if wanted != lastYeelightBrightness {
            if sendYeelightBrightness(wanted) { lastYeelightBrightness = wanted }
        }
    }

    private func scheduleFlow() {
        flowWork?.cancel()
        guard sceneRunning, !heldOff, !flowUnsupported else { return }
        let work = DispatchWorkItem { [weak self] in self?.startFlowIfReady() }
        flowWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6, execute: work)
    }

    private func startFlowIfReady() {
        flowWork = nil
        guard sceneRunning, !heldOff, !flowUnsupported else { return }
        guard connectionReady, isReachable else {
            commandSkipped("flow", reason: connectionReady ? "bulb not answering" : "connection not ready")
            return
        }
        guard let (expression, duration) = YeelightFlow.expression(
            colors: colors, style: style, speed: speed, brightness: brightness
        ) else {
            commandSkipped("flow", reason: "no colors")
            return
        }
        sendYeelight(["method": "set_power", "params": ["on", "smooth", 500]], label: "on")
        flowStartReplyID = sendYeelight(
            ["method": "start_cf", "params": [0, 1, expression]],
            label: "start flow"
        )
        flowActive = true
        log("flow started: \(colors.count) colors, \(style.label), \(duration) ms")
    }

    private func stopFlow(force: Bool = false) {
        let hadFlow = flowActive || flowWork != nil
        flowWork?.cancel()
        flowWork = nil
        flowActive = false
        flowStartReplyID = nil
        if device.kind == .yeelight && (hadFlow || force) {
            sendYeelight(["method": "stop_cf", "params": [Any]()], label: "stop flow")
        }
    }

    private func sendYeelightColor(_ color: BulbColor) -> Bool {
        guard canSendColor() else { commandSkipped("color", reason: "Yeelight command limit"); return false }
        let value = color.redByte * 65536 + color.greenByte * 256 + color.blueByte
        let duration = Int(max(3, min(60, speed)) * 1000)
        sendYeelight([
            "method": "set_rgb",
            "params": [value, "smooth", duration]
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

    @discardableResult private func sendYeelight(_ command: [String: Any], label: String) -> Int {
        let id = nextCommandID()
        var payload = command
        payload["id"] = id
        commandNames[id] = label
        noteCommand()
        yeelight?.send(payload, label: label)
        return id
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
