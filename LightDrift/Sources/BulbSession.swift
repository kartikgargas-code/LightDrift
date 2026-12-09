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
    private var awaitingForegroundFlowStatus = false
    private var flowUnsupported = false
    private var flowWork: DispatchWorkItem?
    private var flowStartReplyID: Int?
    private var flowSignature = ""
    private var flowPendingReason = "main control changed"
    private var flowCheckWork: DispatchWorkItem?
    private var flowCheckReplyID: Int?
    private var fallbackWork: DispatchWorkItem?
    private var yeelightBrightnessWork: DispatchWorkItem?
    private var lastBrightnessSent: Int?
    private var brightnessSentAt: Date?
    private var brightnessCheckPending = false
    private var appliedSolidSignature = ""
    private var paletteBaseSignature = ""
    private var lastWizSentKey = ""
    private var yeelightQueue: [YeelightOutgoing] = []
    private var yeelightSendTimes: [Date] = []
    private var yeelightPumpWork: DispatchWorkItem?
    private var statusQueued = false
    private var quotaPausedUntil: Date?
    private var quotaPauseLogged = false
    private var skippedKey = ""
    private var skippedRepeatCount = 0
    private var skippedLastLoggedAt = Date.distantPast
    private var isStopped = false
    private var isSuspended = false
    private var heldOff = false
    private var holdReported = false
    private var connectionWaitReported = false
    private var lastWizState = ""
    private var lastYeelightState = ""
    private var lastColorLogAt = Date.distantPast
    private var commandNames: [Int: String] = [:]
    private var powerIntentAt: Date?
    private var lastConnectionState = "none"
    private var lastConnectAt = Date.distantPast
    private var yeelightTiming: [String: YeelightTiming] = [:]
    private var powerRetryWorkItems: [Int: DispatchWorkItem] = [:]

    var kind: BulbKind { device.kind }
    var address: String { device.address }
    var displayName: String { device.name }
    var mac: String? { device.mac }
    var isHeldOffByMe: Bool { heldOff }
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
        yeelight?.onWrote = { [weak self] label in self?.noteYeelightWrite(label) }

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
            fallbackWork?.cancel()
            fallbackWork = nil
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

        guard !isSuspended else { return }
        // A WiZ bulb is driven by the step timer. When a plan starts or changes, the first frame goes
        // out here, so an On press shows colors in the same step instead of waiting for another event.
        if device.kind == .wiz && (baseChanged || !wasRunning) {
            tickWiz(now: Date())
            return
        }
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
                scheduleFlow(delay: 0.3, reason: "brightness slider")
            }
        } else {
            scheduleFallbackStep()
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
            sendYeelight(["method": "set_power", "params": ["on", "smooth", 500]], label: "on (\(reason))", kind: .power)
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
        guard sceneRunning, !heldOff, !isQuotaPaused() else { return }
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
        fallbackWork?.cancel()
        fallbackWork = nil
        if device.kind == .wiz {
            wiz?.send(BulbCommand.off(), label: "off (power button)")
        } else {
            stopFlow(force: true, reason: "power button")
            sendYeelight(["method": "set_power", "params": ["off", "sudden", 0]], label: "off (power button)", kind: .power)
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
            sendYeelight(["method": "set_power", "params": ["on", "smooth", 500]], label: "on (power button)", kind: .power)
            // The plan is applied by the model right after this call, in the same step.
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
            scheduleFallbackStep()
        } else {
            scheduleFlow(delay: 0.3, reason: reason)
        }
    }

    /// Leave the bulb at its last color, without sending power or flow-stop commands.
    func setSuspended(_ suspended: Bool) {
        guard suspended != isSuspended, !isStopped else { return }
        isSuspended = suspended
        if suspended {
            awaitingForegroundFlowStatus = device.kind == .yeelight && sceneRunning && flowActive && !solid && !flowUnsupported
            timer?.invalidate()
            timer = nil
            flowWork?.cancel()
            flowWork = nil
            flowCheckWork?.cancel()
            flowCheckWork = nil
            fallbackWork?.cancel()
            fallbackWork = nil
            yeelightBrightnessWork?.cancel()
            yeelightBrightnessWork = nil
            yeelightPumpWork?.cancel()
            yeelightPumpWork = nil
            yeelightQueue.removeAll()
            statusQueued = false
            for (_, work) in powerRetryWorkItems { work.cancel() }
            powerRetryWorkItems.removeAll()
            connectionReady = false
            probeOutstanding = false
            probeSentAt = nil
            pendingStatusProbe = false
            wiz?.cancel()
            yeelight?.cancel()
            if device.kind == .wiz {
                sceneRunning = false
                sceneStart = nil
                solidSent = false
            }
        } else {
            log("waking up")
            startTimer()
            connectFresh(reason: "the app came back to the foreground")
        }
    }

    func stop() {
        isStopped = true
        stopFlow()
        timer?.invalidate()
        timer = nil
        for (_, work) in powerRetryWorkItems { work.cancel() }
        powerRetryWorkItems.removeAll()
        wiz?.cancel()
        yeelight?.cancel()
    }

    // MARK: - Loop

    private func startTimer() {
        timer?.invalidate()
        let ticker = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.step()
        }
        RunLoop.main.add(ticker, forMode: .common)
        timer = ticker
    }

    private func step() {
        guard !isStopped, !isSuspended else { return }
        let now = Date()
        if device.kind == .wiz {
            checkWiz(now: now)
            if sceneRunning {
                tickWiz(now: now)
            }
        } else {
            checkQuotaResume(now: now)
            checkYeelight(now: now)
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
            // Anything received counts as alive, so it is asked only after 15 seconds of silence.
            due = now.timeIntervalSince(lastHeardAt) >= 15.0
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
        guard !isSuspended else { return }
        probeOutstanding = true
        probeSentAt = Date()
        lastProbeAt = Date()
        log("status check sent")
        wiz?.send(BulbCommand.getPilot())
    }

    private func handleWizReply(_ data: Data) {
        if let object = wizObject(from: data) {
            handleWizObject(object)
            noteHeard()
            return
        }
        if let object = lenientWizObject(from: data) {
            handleWizObject(object)
            noteHeard()
            return
        }
        let text = String(decoding: data, as: UTF8.self)
        if readWizFields(from: text) {
            noteHeard()
            return
        }
        log("unexpected reply: \(String(text.prefix(120)))")
        noteHeard()
    }

    private func handleWizObject(_ object: [String: Any]) {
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
            log("unexpected reply: \(String(String(describing: object).prefix(120)))")
        }
    }

    private func wizObject(from data: Data) -> [String: Any]? {
        guard let first = data.firstIndex(of: 0x7b), let last = data.lastIndex(of: 0x7d), first <= last else { return nil }
        guard let object = try? JSONSerialization.jsonObject(with: data.subdata(in: first..<(last + 1))) else { return nil }
        return object as? [String: Any]
    }

    /// The bulb sometimes puts damaged bytes inside its "src" field, which breaks strict JSON.
    /// Decoding the bytes leniently (bad bytes replaced) usually makes the reply readable again.
    private func lenientWizObject(from data: Data) -> [String: Any]? {
        let text = String(decoding: data, as: UTF8.self)
        guard let first = text.firstIndex(of: "{"), let last = text.lastIndex(of: "}"), first <= last else { return nil }
        let slice = String(text[first...last])
        guard let object = try? JSONSerialization.jsonObject(with: Data(slice.utf8)) else { return nil }
        return object as? [String: Any]
    }

    /// Last resort when even a lenient decode fails: read the fields the app needs out of the text.
    private func readWizFields(from text: String) -> Bool {
        let stateText = tolerantField("state", in: text)
        let red = tolerantField("r", in: text).flatMap { Int($0) }
        let green = tolerantField("g", in: text).flatMap { Int($0) }
        let blue = tolerantField("b", in: text).flatMap { Int($0) }
        let dimming = tolerantField("dimming", in: text).flatMap { Int($0) }
        let mac = tolerantField("mac", in: text)
        guard stateText != nil || red != nil || dimming != nil else { return false }

        var parts: [String] = []
        if let stateText = stateText { parts.append("state \(stateText)") }
        if let red = red { parts.append("r \(red)") }
        if let green = green { parts.append("g \(green)") }
        if let blue = blue { parts.append("b \(blue)") }
        if let dimming = dimming { parts.append("dimming \(dimming)") }
        let line = "read from a damaged reply: " + parts.joined(separator: " ")
        if line != lastWizState { lastWizState = line; log(line) }

        if let stateText = stateText {
            let lowered = stateText.lowercased()
            if lowered == "true" || lowered == "false" {
                recordActualPower(lowered == "true")
            }
        }
        if let mac = mac, !mac.isEmpty, mac.lowercased() != (device.mac ?? "").lowercased() {
            device.mac = mac
            log("remembered its MAC address")
            onDeviceChanged?(device)
        }
        return true
    }

    private func tolerantField(_ key: String, in text: String) -> String? {
        guard let found = text.range(of: "\"\(key)\"") else { return nil }
        var index = found.upperBound
        while index < text.endIndex, text[index] == " " || text[index] == "\t" {
            index = text.index(after: index)
        }
        guard index < text.endIndex, text[index] == ":" else { return nil }
        index = text.index(after: index)
        while index < text.endIndex, text[index] == " " {
            index = text.index(after: index)
        }
        guard index < text.endIndex else { return nil }
        if text[index] == "\"" {
            let start = text.index(after: index)
            guard let end = text[start...].firstIndex(of: "\"") else { return nil }
            return String(text[start..<end])
        }
        var end = index
        while end < text.endIndex, text[end] != ",", text[end] != "}", text[end] != "]" {
            end = text.index(after: end)
        }
        return String(text[index..<end]).trimmingCharacters(in: .whitespacesAndNewlines)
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
        // A quota error pauses every send to this bulb, status checks included.
        guard !isQuotaPaused() else { return }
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

        // Anything received counts as alive, so it is asked only after 15 seconds of silence.
        // While the bulb is lost it is checked every 3 seconds instead.
        let gap: TimeInterval = isReachable ? 15.0 : 3.0
        guard now.timeIntervalSince(lastHeardAt) >= gap else { return }
        guard !statusQueued else { return }
        guard now.timeIntervalSince(lastProbeAt) >= gap else { return }

        if !connectionReady {
            connectFresh(reason: "nothing has been heard for 15 seconds")
            return
        }
        if !isReachable {
            connectFresh(reason: "bulb is lost, checking on a fresh connection")
            return
        }
        sendYeelightStatus()
    }

    private func sendYeelightStatus() {
        guard !isSuspended else { return }
        statusQueued = true
        lastProbeAt = Date()
        log("status check sent")
        sendYeelight(
            ["method": "get_prop", "params": ["power", "rgb", "bright", "flowing"]],
            label: "status",
            kind: .status,
            fixedID: statusID
        )
    }

    private func handleYeelightReply(id: Int, result: Any?, text: String) {
        let isFlowReply = id == flowStartReplyID
        let isFlowCheck = id == flowCheckReplyID
        let label = id == statusID ? "status" : commandNames.removeValue(forKey: id)
        let name = label ?? "command"
        let lowered = text.lowercased()

        if let label = label, let timing = yeelightTiming.removeValue(forKey: label) {
            log("\(label) reply \(Int(Date().timeIntervalSince(timing.tappedAt) * 1000)) ms after the tap")
        }

        if lowered.contains("quota") {
            log("\(name) reply: \(String(text.prefix(100)))")
            enterQuotaPause()
            noteHeard()
            return
        }

        log("\(name) reply: \(isFlowReply ? text : String(text.prefix(120)))")

        if isFlowCheck {
            flowCheckReplyID = nil
            let flowing = (result as? [String])?.first ?? ""
            if flowing == "1" {
                log("the bulb confirmed the flow is running")
            } else {
                Log.line("WARNING: \(device.name): the bulb is not running a flow (flowing \(flowing))")
            }
        }

        if isFlowReply {
            flowStartReplyID = nil
            if lowered.contains("error") {
                flowActive = false
                appliedSolidSignature = ""
                if lowered.contains("not supported") || lowered.contains("unsupported") || lowered.contains("invalid method") {
                    flowUnsupported = true
                    lastYeelightIndex = -1
                    lastYeelightBrightness = -1
                    lastYeelightChangeAt = .distantPast
                    log("this bulb does not support flows; changing one color every 3 seconds instead")
                    scheduleFallbackStep()
                } else {
                    log("flow was not accepted: \(String(text.prefix(100)))")
                }
            }
        }
        if id == statusID, let values = result as? [String], values.count >= 3 {
            let state = "power \(values[0]) rgb \(values[1]) bright \(values[2])"
            if state != lastYeelightState { lastYeelightState = state; log(state) }
            if values[0] == "on" { recordActualPower(true) }
            if values[0] == "off" { recordActualPower(false) }
            if let bright = Int(values[2]) { checkYeelightBrightness(reported: bright) }
            if awaitingForegroundFlowStatus, values.count >= 4 {
                awaitingForegroundFlowStatus = false
                flowActive = values[3] == "1"
                if flowActive {
                    log("the bulb's existing flow is still running")
                } else if sceneRunning && !heldOff {
                    scheduleFlow(delay: 0.3, reason: "flow stopped while the app was closed")
                }
            }
        }
        noteHeard()
    }

    private func handleYeelightProps(_ params: [String: Any]) {
        if let flowing = params["flowing"] as? Int {
            flowActive = flowing != 0
            if awaitingForegroundFlowStatus {
                awaitingForegroundFlowStatus = false
                if !flowActive && sceneRunning && !heldOff {
                    scheduleFlow(delay: 0.3, reason: "flow stopped while the app was closed")
                }
            }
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
        guard !isSuspended else { return }
        lastConnectionState = state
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
        if connectionReady && device.kind == .yeelight && sceneRunning && !flowUnsupported && !solid && !awaitingForegroundFlowStatus {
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
        // Only a real return re-applies the plan: a normal reply never sends anything back.
        if device.kind == .yeelight && !wasReachable { reappliedAfterReturn() }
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
        guard !isSuspended else { return }
        connectionReady = false
        connectionWaitReported = false
        solidSent = false
        appliedSolidSignature = ""
        lastColorLogAt = .distantPast
        if device.kind == .yeelight {
            flowWork?.cancel()
            flowWork = nil
            if !awaitingForegroundFlowStatus {
                flowActive = false
                flowSignature = ""
            }
            flowStartReplyID = nil
            flowCheckWork?.cancel()
            flowCheckWork = nil
            flowCheckReplyID = nil
            statusQueued = false
        }
        probeOutstanding = false
        probeSentAt = nil
        pendingStatusProbe = false
        notReadySince = nil
        consecutiveMisses = 0
        lastProbeAt = Date()
        lastConnectAt = Date()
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
        guard !isSuspended else { return }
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

    /// Only for a bulb that answers "method not supported": one color every 3 seconds, never more.
    /// A bulb that runs a flow is never driven this way, because the flow runs on the bulb by itself.
    private func scheduleFallbackStep() {
        guard flowUnsupported, sceneRunning, !heldOff, !isStopped, !isSuspended, fallbackWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.fallbackWork = nil
            self.fallbackStep()
        }
        fallbackWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 3, execute: work)
    }

    private func fallbackStep() {
        guard flowUnsupported, sceneRunning, !heldOff, !isStopped, !isQuotaPaused() else { return }
        guard !colors.isEmpty, let start = sceneStart else { return }
        guard canDriveScene(reason: "slow color change") else {
            scheduleFallbackStep()
            return
        }
        let elapsed = Date().timeIntervalSince(start)
        let secondsPerColor = max(3, min(60, speed))
        let position = elapsed / secondsPerColor
        let index = colors.count == 1 ? 0 : Int(floor(position)) % colors.count
        if index != lastYeelightIndex {
            sendYeelightColor(colors[index], reason: "slow color change")
            lastYeelightIndex = index
        }
        let wanted = Int(max(1, min(100, brightness)).rounded())
        if wanted != lastYeelightBrightness {
            sendYeelightBrightness(wanted, reason: "slow color change")
        }
        scheduleFallbackStep()
    }

    private func scheduleFlow(delay: TimeInterval = 0.6, reason: String = "main control changed") {
        flowWork?.cancel()
        discardQueuedFlows()
        guard sceneRunning, !heldOff, !isSuspended, !flowUnsupported, !solid, !isQuotaPaused() else { return }
        flowPendingReason = reason
        let work = DispatchWorkItem { [weak self] in self?.startFlowIfReady() }
        flowWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func discardQueuedFlows() {
        for item in yeelightQueue where item.kind == .flow {
            if let id = item.payload["id"] as? Int { commandNames.removeValue(forKey: id) }
        }
        yeelightQueue.removeAll { $0.kind == .flow }
    }

    /// One start_cf per change: the flow then runs on the bulb by itself, even if the app is closed.
    private func startFlowIfReady() {
        flowWork = nil
        let reason = flowPendingReason
        guard sceneRunning, !heldOff, !flowUnsupported, !solid, !isQuotaPaused() else { return }
        guard canDriveScene(reason: reason) else { return }
        guard let (expression, duration) = YeelightFlow.expression(
            colors: colors, style: style, speed: speed, brightness: brightness
        ) else {
            log("nothing sent (\(reason)): there are no colors")
            return
        }
        let signature = "\(paletteSignature)|flow|\(expression)"
        if flowActive && signature == flowSignature { return }
        if !flowActive || (intendedPower ?? actualPower) != true {
            sendYeelight(["method": "set_power", "params": ["on", "smooth", 500]], label: "on (\(reason))", kind: .power)
        }
        flowStartReplyID = sendYeelight(
            ["method": "start_cf", "params": [0, 1, expression]],
            label: "start flow (\(reason))",
            kind: .flow
        )
        flowSignature = signature
        flowActive = true
        log("flow started (\(reason)): \(colors.count) colors, \(style.label), \(duration) ms")
    }

    private func stopFlow(force: Bool = false, reason: String = "main control changed") {
        let hadFlow = flowActive || flowWork != nil
        flowWork?.cancel()
        flowWork = nil
        discardQueuedFlows()
        flowActive = false
        flowSignature = ""
        flowStartReplyID = nil
        flowCheckWork?.cancel()
        flowCheckWork = nil
        flowCheckReplyID = nil
        if device.kind == .yeelight && (hadFlow || force) {
            sendYeelight(["method": "stop_cf", "params": [Any]()], label: "stop flow (\(reason))", kind: .power)
        }
    }

    /// Two seconds after a flow starts the bulb is asked whether it is really flowing.
    private func scheduleFlowCheck() {
        flowCheckWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, !self.isStopped else { return }
            self.flowCheckWork = nil
            guard self.sceneRunning, !self.heldOff, self.flowActive, !self.isQuotaPaused() else { return }
            self.flowCheckReplyID = self.sendYeelight(
                ["method": "get_prop", "params": ["flowing"]],
                label: "check flow",
                kind: .flow
            )
        }
        flowCheckWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: work)
    }

    @discardableResult
    private func sendYeelightColor(_ color: BulbColor, reason: String) -> Bool {
        guard !isQuotaPaused() else { return false }
        if color.redByte == color.greenByte && color.greenByte == color.blueByte {
            log("white sent as color temperature")
            sendYeelight([
                "method": "set_ct_abx",
                "params": [4000, "smooth", 500]
            ], label: "white as color temperature (\(reason))", kind: .color)
        } else {
            let value = color.redByte * 65536 + color.greenByte * 256 + color.blueByte
            let duration = Int(max(3, min(60, speed)) * 1000)
            sendYeelight([
                "method": "set_rgb",
                "params": [value, "smooth", duration]
            ], label: "color \(color.redByte),\(color.greenByte),\(color.blueByte) (\(reason))", kind: .color)
        }
        lastYeelightChangeAt = Date()
        return true
    }

    @discardableResult
    private func sendYeelightBrightness(_ level: Int, reason: String) -> Bool {
        guard !isQuotaPaused() else { return false }
        let clamped = max(1, min(100, level))
        sendYeelight([
            "method": "set_bright",
            "params": [clamped, "smooth", 500]
        ], label: "brightness \(clamped) (\(reason))", kind: .color)
        lastYeelightBrightness = clamped
        lastBrightnessSent = clamped
        brightnessSentAt = Date()
        brightnessCheckPending = true
        lastYeelightChangeAt = Date()
        return true
    }

    /// Power commands (on, off, stop_cf) skip the queue and the rate limit entirely: they go first,
    /// on a fresh connection if the one held is stale, and are retried once if nothing comes back.
    @discardableResult
    private func sendYeelightPriority(_ command: [String: Any], label: String) -> Int {
        let id = nextCommandID()
        var payload = command
        payload["id"] = id
        commandNames[id] = label

        let now = Date()
        let silence = now.timeIntervalSince(lastHeardAt)
        yeelightTiming[label] = YeelightTiming(label: label, tappedAt: now, state: lastConnectionState, silence: silence)
        log("\(label) tapped, connection \(lastConnectionState), quiet \(Int(silence * 1000)) ms")

        guard !isQuotaPaused() else {
            log("\(label) held back: quota pause")
            return id
        }

        let needsFresh = !connectionReady || silence > 10
        let justConnected = now.timeIntervalSince(lastConnectAt) < 1.0
        if needsFresh && !justConnected {
            let why = connectionReady ? "nothing heard for \(Int(silence)) s" : "connection not ready"
            log("\(label) opening a fresh connection first (\(why))")
            connectFresh(reason: "power command needs a fresh connection")
        }

        yeelightSendTimes.append(now)
        yeelight?.send(payload, label: label)
        schedulePowerRetry(id: id, label: label, payload: payload)
        return id
    }

    /// One retry only: if the command was not answered in 1.5 seconds, reconnect and send it again.
    private func schedulePowerRetry(id: Int, label: String, payload: [String: Any]) {
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, !self.isStopped else { return }
            self.powerRetryWorkItems.removeValue(forKey: id)
            guard self.commandNames[id] != nil else { return }
            guard !self.isQuotaPaused() else { return }
            self.log("no reply to \(label) within 1.5 s, opening a fresh connection and sending it once more")
            self.connectFresh(reason: "the power command was not answered")
            self.yeelightSendTimes.append(Date())
            self.yeelight?.send(payload, label: label)
        }
        powerRetryWorkItems[id] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5, execute: work)
    }

    private func noteYeelightWrite(_ label: String) {
        guard let timing = yeelightTiming[label] else { return }
        log("\(label) written \(Int(Date().timeIntervalSince(timing.tappedAt) * 1000)) ms after the tap")
    }

    // MARK: - Yeelight send queue
    //
    // Every command to a Yeelight bulb goes through one queue: an average of 20 commands a minute
    // with a burst of 8, and power commands always ahead of color commands. Nothing is ever sent
    // outside that budget, and a quota error stops every send to the bulb for 65 seconds.

    private func isQuotaPaused() -> Bool {
        guard let until = quotaPausedUntil else { return false }
        return Date() < until
    }

    private func enterQuotaPause() {
        let alreadyPaused = isQuotaPaused()
        quotaPausedUntil = Date().addingTimeInterval(65)
        yeelightQueue.removeAll()
        yeelightPumpWork?.cancel()
        yeelightPumpWork = nil
        flowCheckWork?.cancel()
        flowCheckWork = nil
        flowCheckReplyID = nil
        flowStartReplyID = nil
        flowActive = false
        flowSignature = ""
        appliedSolidSignature = ""
        statusQueued = false
        probeOutstanding = false
        probeSentAt = nil
        if !alreadyPaused || !quotaPauseLogged {
            log("the bulb reported a quota error, so every send to it pauses for 65 seconds")
        }
        quotaPauseLogged = true
    }

    private func checkQuotaResume(now: Date) {
        guard let until = quotaPausedUntil else { return }
        guard now >= until else { return }
        quotaPausedUntil = nil
        quotaPauseLogged = false
        log("the quota pause is over, re-applying the current plan once")
        reapplyYeelightPlan(reason: "quota pause ended")
    }

    private func scheduleYeelightPump(after delay: TimeInterval) {
        guard yeelightPumpWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self = self else { return }
            self.yeelightPumpWork = nil
            self.pumpYeelightQueue()
        }
        yeelightPumpWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + max(0.2, delay), execute: work)
    }

    private func pumpYeelightQueue() {
        guard !isStopped, !isSuspended, !isQuotaPaused() else { return }
        while !yeelightQueue.isEmpty {
            let now = Date()
            yeelightSendTimes = yeelightSendTimes.filter { now.timeIntervalSince($0) < 60 }
            let recent = yeelightSendTimes.filter { now.timeIntervalSince($0) < 10 }
            if yeelightSendTimes.count >= 20 || recent.count >= 8 {
                var wait: TimeInterval = 0.2
                if recent.count >= 8, let oldest = recent.min() {
                    wait = max(wait, 10 - now.timeIntervalSince(oldest))
                }
                if yeelightSendTimes.count >= 20, let oldest = yeelightSendTimes.min() {
                    wait = max(wait, 60 - now.timeIntervalSince(oldest))
                }
                scheduleYeelightPump(after: wait)
                return
            }

            let item = yeelightQueue.removeFirst()
            if item.kind == .color, now.timeIntervalSince(item.queuedAt) > 5 { continue }
            if item.kind == .flow, now.timeIntervalSince(item.queuedAt) > 20 { continue }

            yeelightSendTimes.append(now)
            if item.kind == .status {
                statusQueued = false
                probeOutstanding = true
                probeSentAt = now
                lastProbeAt = now
            }
            yeelight?.send(item.payload, label: item.label)
            if item.kind == .flow {
                scheduleFlowCheck()
            }
        }
    }

    private func nextCommandID() -> Int {
        commandID += 1
        if commandID > 100000 {
            commandID = 1
        }
        return commandID
    }

    @discardableResult
    private func sendYeelight(_ command: [String: Any], label: String, kind: YeelightKind = .color, fixedID: Int? = nil) -> Int {
        guard !isSuspended else { return -1 }
        if kind == .power {
            return sendYeelightPriority(command, label: label)
        }
        let id = fixedID ?? nextCommandID()
        var payload = command
        payload["id"] = id
        if fixedID == nil { commandNames[id] = label }
        guard !isQuotaPaused() else {
            commandSkipped(label, reason: "quota pause")
            return id
        }
        let item = YeelightOutgoing(payload: payload, label: label, kind: kind, queuedAt: Date())
        if kind == .status { statusQueued = true }
        if kind == .power, let index = yeelightQueue.firstIndex(where: { $0.kind != .power }) {
            yeelightQueue.insert(item, at: index)
        } else {
            yeelightQueue.append(item)
        }
        pumpYeelightQueue()
        return id
    }

    private func commandSent(_ label: String, address: String) {
        if label != "scene update" && label != "status" { log("sent \(label) to \(address)") }
    }

    /// A repeated reason is logged once, then as one "repeated N times" line every 10 seconds.
    private func commandSkipped(_ label: String, reason: String) {
        let key = "\(label) not sent: \(reason)"
        if key != skippedKey {
            if skippedRepeatCount > 0 {
                log("\(skippedKey) (repeated \(skippedRepeatCount) times)")
            }
            skippedKey = key
            skippedRepeatCount = 0
            skippedLastLoggedAt = Date()
            log(key)
            return
        }
        skippedRepeatCount += 1
        guard Date().timeIntervalSince(skippedLastLoggedAt) >= 10 else { return }
        log("\(key) (repeated \(skippedRepeatCount) times)")
        skippedRepeatCount = 0
        skippedLastLoggedAt = Date()
    }

    private func canDriveScene(reason: String = "scene update") -> Bool {
        guard !isQuotaPaused() else { return false }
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

private enum YeelightKind: Equatable {
    case power
    case status
    case flow
    case color
}

private struct YeelightOutgoing {
    let payload: [String: Any]
    let label: String
    let kind: YeelightKind
    let queuedAt: Date
}

private struct YeelightTiming {
    let label: String
    let tappedAt: Date
    let state: String
    let silence: TimeInterval
}
