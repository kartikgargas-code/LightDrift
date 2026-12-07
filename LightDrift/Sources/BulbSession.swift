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
    private var pendingStatusProbe = false
    private var notReadySince: Date?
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
    private var flowPendingReason = "main control changed"
    private var yeelightBrightnessWork: DispatchWorkItem?
    private var lastBrightnessSent: Int?
    private var brightnessSentAt: Date?
    private var brightnessCheckPending = false
    private var appliedSolidSignature = ""
    private var paletteBaseSignature = ""
    private var lastWizSentKey = ""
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
        yeelight?.onProps = { [weak self] params in
            self?.handleYeelightProps(params)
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
                appliedSolidSignature = ""
            }
            return
        }
        let wasRunning = sceneRunning
        self.colors = colors
        self.brightness = brightness
        if self.solid != solid {
            solidSent = false
            appliedSolidSignature = ""
        }
        self.solid = solid
        self.style = style
        self.speed = speed

        let baseSignature = colors.map { "\($0.redByte)-\($0.greenByte)-\($0.blueByte)" }.joined(separator: ",")
            + "|" + style.rawValue
            + "|" + String(speed)
            + "|" + (solid ? "solid" : "flow")
        let signature = baseSignature + "|" + String(brightness)
        let baseChanged = baseSignature != paletteBaseSignature
        let brightnessOnly = wasRunning && !baseChanged && signature != paletteSignature
        paletteBaseSignature = baseSignature
        paletteSignature = signature

        if baseChanged || !wasRunning {
            solidSent = false
            lastColorLogAt = .distantPast
            lastYeelightIndex = -1
            lastYeelightBrightness = -1
            lastYeelightPulseAt = Date.distantPast
            appliedSolidSignature = ""
        }
        sceneRunning = true
        sceneStart = clockStart

        guard device.kind == .yeelight else { return }
        let reason = brightnessOnly ? "brightness slider" : "main control changed"
        if solid {
            guard signature != appliedSolidSignature else { return }
            if applyYeelightSolid(reason: reason, brightnessOnly: brightnessOnly) {
                appliedSolidSignature = signature
            }
        } else if !flowUnsupported {
            if baseChanged || !wasRunning {
                scheduleFlow(delay: 0.3, reason: "main control changed")
            } else if brightnessOnly {
                scheduleFlow(delay: 0.4, reason: "brightness slider")
            }
        }
    }

    @discardableResult
    private func applyYeelightSolid(reason: String, brightnessOnly: Bool) -> Bool {
        guard sceneRunning, !heldOff else { return false }
        guard let color = colors.first else {
            log("nothing sent (\(reason)): there are no colors")
            return false
        }
        guard canDriveScene(reason: reason) else { return false }
        if brightnessOnly {
            scheduleYeelightBrightness(reason: reason, delay: 0.4)
            return true
        }
        if flowActive || flowWork != nil {
            stopFlow(reason: reason)
        }
        if intendedPower != true {
            sendYeelight(["method": "set_power", "params": ["on", "smooth", 500]], label: "on (\(reason))")
        }
        sendYeelightColor(color, reason: reason)
        scheduleYeelightBrightness(reason: reason, delay: 0)
        return true
    }

    private func scheduleYeelightBrightness(reason: String, delay: TimeInterval) {
        yeelightBrightnessWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.sendYeelightBrightnessNow(reason: reason) }
        yeelightBrightnessWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func sendYeelightBrightnessNow(reason: String) {
        yeelightBrightnessWork = nil
        guard sceneRunning, !heldOff else { return }
        guard canDriveScene(reason: reason) else { return }
        let level = Int(max(1, min(100, brightness)).rounded())
        sendYeelightBrightness(level, reason: reason)
    }

    private func reappliedAfterReturn() {
        guard sceneRunning, !heldOff else { return }
        if solid {
            guard appliedSolidSignature.isEmpty else { return }
            if applyYeelightSolid(reason: "bulb back", brightnessOnly: false) {
                appliedSolidSignature = paletteSignature
            }
        } else if !flowUnsupported && !flowActive {
            scheduleFlow(delay: 0.3, reason: "bulb back")
        }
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
        appliedSolidSignature = ""
        yeelightBrightnessWork?.cancel()
        yeelightBrightnessWork = nil
        if device.kind == .wiz {
            wiz?.send(BulbCommand.off(), label: "off (power button)")
        } else {
            stopFlow(force: true, reason: "power button")
            sendYeelight(["method": "set_power", "params": ["off", "smooth", 500]], label: "off (power button)")
        }
    }

    func releaseHold() { heldOff = false; holdReported = false }

    func powerOn() {
        intendedPower = true
        powerIntentAt = Date()
        lastProbeAt = .distantPast
        releaseHold()
        appliedSolidSignature = ""
        if device.kind == .wiz {
            wiz?.send(BulbCommand.on(), label: "on (power button)")
            solidSent = false
        } else {
            sendYeelight(["method": "set_power", "params": ["on", "smooth", 500]], label: "on (power button)")
            reapplyYeelightPlan(reason: "power button")
        }
    }

    private func reapplyYeelightPlan(reason: String) {
        guard sceneRunning, !heldOff, !colors.isEmpty else {
            log("nothing sent (\(reason)): nothing is running")
            return
        }
        if solid {
            sendYeelightColor(colors[0], reason: reason)
            scheduleYeelightBrightness(reason: reason, delay: 0)
            appliedSolidSignature = paletteSignature
        } else if flowUnsupported {
            lastYeelightIndex = -1
        } else {
            scheduleFlow(delay: 0.3, reason: reason)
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

        // A status check that is due while the connection is still settling waits for it instead of
        // replacing it: up to 2 seconds, exactly like the address scan waits for a reply.
        if pendingStatusProbe {
            if connectionReady {
                pendingStatusProbe = false
                notReadySince = nil
                log("connection became ready, sending the waiting status check")
                sendWizStatus()
            } else if let since = notReadySince, now.timeIntervalSince(since) >= 2.0 {
                pendingStatusProbe = false
                notReadySince = nil
                connectFresh(reason: "the connection was not ready for 2 seconds")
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
            pendingStatusProbe = true
            notReadySince = now
            log("status check waiting up to 2s for the connection to become ready")
            return
        }
        notReadySince = nil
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
        guard let object = wizObject(from: data) else {
            log("unexpected reply: \(String(reply.prefix(120)))")
            noteHeard()
            return
        }
        let method = object["method"] as? String ?? ""
        if let error = object["error"] {
            log("WiZ reported a problem: \(String(String(describing: error).prefix(120)))")
        } else if let result = object["result"] as? [String: Any] {
            if (result["success"] as? Bool) == false {
                log("WiZ did not accept the \(method.isEmpty ? "last" : method) command")
            } else if let state = result["state"], method != "setPilot" || probeOutstanding {
                let line = "state \(state) r \(result["r"] ?? "?") g \(result["g"] ?? "?") b \(result["b"] ?? "?") dimming \(result["dimming"] ?? "?")"
                if line != lastWizState { lastWizState = line; log(line) }
                if let power = state as? Bool, method == "getPilot" || probeOutstanding { recordActualPower(power) }
            }
            captureMac(from: object)
        } else {
            log("unexpected reply: \(String(reply.prefix(120)))")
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
            if let bright = Int(values[2]) { checkYeelightBrightness(reported: bright) }
        }
        noteHeard()
    }

    private func handleYeelightProps(_ params: [String: Any]) {
        if let flowing = params["flowing"] as? Int {
            flowActive = flowing != 0
        }
        if let bright = params["bright"] as? Int {
            checkYeelightBrightness(reported: bright)
        }
        if let power = params["power"] as? String {
            recordActualPower(power == "on")
        }
        noteHeard()
    }

    private func checkYeelightBrightness(reported: Int) {
        guard brightnessCheckPending, let sent = lastBrightnessSent, let at = brightnessSentAt else { return }
        guard Date().timeIntervalSince(at) >= 5 else { return }
        brightnessCheckPending = false
        guard abs(reported - sent) > 1 else { return }
        Log.line("WARNING: \(device.name): brightness asked \(sent) but the bulb reports \(reported)")
    }

    // MARK: - Shared connection state

    private func handleState(_ state: String) {
        connectionReady = state == "ready"
        if connectionReady {
            connectionWaitReported = false
            pendingStatusProbe = false
            notReadySince = nil
        }
        if connectionReady && !probeOutstanding {
            if device.kind == .wiz {
                sendWizStatus()
            } else {
                sendYeelightStatus()
            }
        }
        if connectionReady && device.kind == .yeelight && sceneRunning && !flowUnsupported && !solid {
            scheduleFlow(delay: 0.6, reason: "bulb back")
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
        if device.kind == .yeelight { reappliedAfterReturn() }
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
        appliedSolidSignature = ""
        lastColorLogAt = .distantPast
        if device.kind == .yeelight {
            flowWork?.cancel()
            flowWork = nil
            flowActive = false
            flowStartReplyID = nil
        }
        probeOutstanding = false
        probeSentAt = nil
        pendingStatusProbe = false
        notReadySince = nil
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
        let key = "\(frame.red),\(frame.green),\(frame.blue) brightness \(frame.dimming)"
        let changed = key != lastWizSentKey
        lastWizSentKey = key
        let label = changed && now.timeIntervalSince(lastColorLogAt) >= 2 ? "color \(key)" : "scene update"
        if label != "scene update" { lastColorLogAt = now }
        wiz?.send(BulbCommand.setPilot(frame), label: label)
        if solid { solidSent = true }
    }

    private func tickYeelight(now: Date) {
        guard flowUnsupported else { return }
        guard !heldOff else { return }
        guard canDriveScene(reason: "scene step") else { return }
        guard let start = sceneStart, !colors.isEmpty else { return }
        guard now.timeIntervalSince(lastYeelightChangeAt) >= 1.5 else { return }
        let elapsed = now.timeIntervalSince(start)
        let secondsPerColor = max(3, min(60, speed))
        let position = elapsed / secondsPerColor
        let index = colors.count == 1 ? 0 : Int(floor(position)) % colors.count

        if index != lastYeelightIndex {
            if sendYeelightColor(colors[index], reason: "scene step") { lastYeelightIndex = index }
            return
        }

        let wanted = Int(max(1, min(100, brightness)).rounded())
        if wanted != lastYeelightBrightness {
            sendYeelightBrightness(wanted, reason: "scene step")
        }
    }

    private func scheduleFlow(delay: TimeInterval = 0.6, reason: String = "main control changed") {
        flowWork?.cancel()
        guard sceneRunning, !heldOff, !flowUnsupported, !solid else { return }
        flowPendingReason = reason
        let work = DispatchWorkItem { [weak self] in self?.startFlowIfReady() }
        flowWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func startFlowIfReady() {
        flowWork = nil
        let reason = flowPendingReason
        guard sceneRunning, !heldOff, !flowUnsupported, !solid else { return }
        guard canDriveScene(reason: reason) else { return }
        guard let (expression, duration) = YeelightFlow.expression(
            colors: colors, style: style, speed: speed, brightness: brightness
        ) else {
            log("nothing sent (\(reason)): there are no colors")
            return
        }
        if flowActive {
            sendYeelight(["method": "stop_cf", "params": [Any]()], label: "stop flow (\(reason))")
        }
        sendYeelight(["method": "set_power", "params": ["on", "smooth", 500]], label: "on (\(reason))")
        flowStartReplyID = sendYeelight(
            ["method": "start_cf", "params": [0, 1, expression]],
            label: "start flow (\(reason))"
        )
        flowActive = true
        log("flow started (\(reason)): \(colors.count) colors, \(style.label), \(duration) ms")
    }

    private func stopFlow(force: Bool = false, reason: String = "main control changed") {
        let hadFlow = flowActive || flowWork != nil
        flowWork?.cancel()
        flowWork = nil
        flowActive = false
        flowStartReplyID = nil
        if device.kind == .yeelight && (hadFlow || force) {
            sendYeelight(["method": "stop_cf", "params": [Any]()], label: "stop flow (\(reason))")
        }
    }

    @discardableResult
    private func sendYeelightColor(_ color: BulbColor, reason: String) -> Bool {
        guard canSendColor() else { commandSkipped("color", reason: "Yeelight command limit"); return false }
        if color.redByte == color.greenByte && color.greenByte == color.blueByte {
            log("white sent as color temperature")
            sendYeelight([
                "method": "set_ct_abx",
                "params": [4000, "smooth", 500]
            ], label: "white as color temperature (\(reason))")
        } else {
            let value = color.redByte * 65536 + color.greenByte * 256 + color.blueByte
            let duration = Int(max(3, min(60, speed)) * 1000)
            sendYeelight([
                "method": "set_rgb",
                "params": [value, "smooth", duration]
            ], label: "color \(color.redByte),\(color.greenByte),\(color.blueByte) (\(reason))")
        }
        lastYeelightChangeAt = Date()
        return true
    }

    @discardableResult
    private func sendYeelightBrightness(_ level: Int, reason: String) -> Bool {
        guard canSendColor() else { commandSkipped("brightness", reason: "Yeelight command limit"); return false }
        let clamped = max(1, min(100, level))
        sendYeelight([
            "method": "set_bright",
            "params": [clamped, "smooth", 500]
        ], label: "brightness \(clamped) (\(reason))")
        lastYeelightBrightness = clamped
        lastBrightnessSent = clamped
        brightnessSentAt = Date()
        brightnessCheckPending = true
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

    private func canDriveScene(reason: String = "scene update") -> Bool {
        guard isReachable, connectionReady else {
            if !connectionWaitReported {
                log("nothing sent (\(reason)): \(connectionReady ? "bulb not answering" : "connection not ready")")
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
