import Foundation
import SwiftUI
import UIKit

final class AppModel: ObservableObject {
    @Published var settings: AppSettings {
        didSet { settingsChanged() }
    }
    @Published var isRunning = false
    @Published var isBulbReachable = false
    @Published var statusText = "Looking for your bulb"
    @Published var runningSceneID: UUID?
    @Published var foundBulbs: [String] = []
    @Published var isFindingBulbs = false
    @Published var finderNote = ""

    private let bulb = BulbLink()
    private let finder = BulbFinder()
    private var engineTimer: Timer?
    private var statusTimer: Timer?
    private var sceneStart: Date?
    private var runningName = "My colors"
    private var statusProbeOutstanding = false
    private var statusProbeSentAt: Date?
    private var missedStatusReplies = 0
    private var consecutiveStatusMisses = 0
    private var lastReplyAt = Date()
    private var lastStatusRequestAt = Date()
    private var connectionReady = false
    private var lastConnectedAddress = ""
    private var saveWorkItem: DispatchWorkItem?
    private var audioRunning = false
    private var backgroundObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?

    init() {
        settings = SettingsStore.load()

        bulb.onResponse = { [weak self] data in
            self?.handleReply(data)
        }
        bulb.onFailure = { [weak self] message in
            self?.logError(message)
        }
        bulb.onState = { [weak self] state in
            self?.handleConnectionState(state)
        }

        backgroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.appDidEnterBackground()
        }
        foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.appWillEnterForeground()
        }

        connectBulb()
        startTimers()
        startAutoScene()
    }

    deinit {
        engineTimer?.invalidate()
        statusTimer?.invalidate()
        saveWorkItem?.cancel()
        if let observer = backgroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = foregroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    // MARK: - Running

    func togglePower() {
        if isRunning {
            turnOff()
        } else {
            turnOn()
        }
    }

    func turnOn() {
        guard !settings.colors.isEmpty else { return }
        reconnectBulb(reason: "Start pressed")
        beginRunning(name: currentSceneName)
    }

    func turnOff(source: String = "Off") {
        Log.line("\(source) pressed")
        guard isRunning else { return }
        isRunning = false
        sceneStart = nil
        runningSceneID = nil
        statusProbeOutstanding = false
        statusProbeSentAt = nil
        missedStatusReplies = 0
        consecutiveStatusMisses = 0
        lastStatusRequestAt = Date()
        bulb.send(BulbCommand.off())
        updateAudio()
        statusText = isBulbReachable ? "Bulb found" : "Bulb not answering, waiting"
    }

    func runScene(_ scene: LightScene) {
        settings.colors = scene.colors
        settings.style = scene.style
        settings.speed = scene.speed
        settings.brightness = scene.brightness
        runningSceneID = scene.id
        beginRunning(name: scene.name)
    }

    private var currentSceneName: String {
        if let id = runningSceneID, let scene = settings.scenes.first(where: { $0.id == id }) {
            return scene.name
        }
        return "My colors"
    }

    private func beginRunning(name: String) {
        runningName = name
        isRunning = true
        sceneStart = Date()
        updateAudio()
        statusText = isBulbReachable ? "Running: \(name)" : "Bulb not answering, waiting"
        if isBulbReachable {
            tick()
        }
        Log.line("Start pressed (\(name))")
    }

    // MARK: - Colors

    func addColor(_ color: BulbColor) {
        guard settings.colors.count < 12 else { return }
        settings.colors.append(color)
    }

    func deleteColors(at offsets: IndexSet) {
        settings.colors.remove(atOffsets: offsets)
    }

    func moveColors(from source: IndexSet, to destination: Int) {
        settings.colors.move(fromOffsets: source, toOffset: destination)
    }

    func colorBinding(for id: UUID) -> Binding<Color> {
        Binding(
            get: {
                let stored = self.settings.colors.first(where: { $0.id == id })
                return stored?.color ?? Color.white
            },
            set: { newColor in
                guard let index = self.settings.colors.firstIndex(where: { $0.id == id }) else { return }
                self.settings.colors[index].update(from: newColor)
            }
        )
    }

    // MARK: - Scenes

    func saveScene(named rawName: String) {
        guard settings.scenes.count < 10 else { return }
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        let scene = LightScene(
            name: name,
            colors: settings.colors,
            style: settings.style,
            speed: settings.speed,
            brightness: settings.brightness
        )
        settings.scenes.append(scene)
        Log.line("Saved scene \(name)")
    }

    func deleteScenes(at offsets: IndexSet) {
        let removedIDs = offsets.map { settings.scenes[$0].id }
        settings.scenes.remove(atOffsets: offsets)
        if let autoID = settings.autoStartSceneID, removedIDs.contains(autoID) {
            settings.autoStartSceneID = nil
        }
        if let runningID = runningSceneID, removedIDs.contains(runningID) {
            runningSceneID = nil
        }
    }

    func toggleAutoStart(_ id: UUID) {
        settings.autoStartSceneID = settings.autoStartSceneID == id ? nil : id
    }

    // MARK: - Bulb

    func findBulbs() {
        guard !isFindingBulbs else { return }
        isFindingBulbs = true
        foundBulbs = []
        finderNote = "Looking around your Wi-Fi…"

        guard let prefix = NetworkInfo.subnetPrefix() else {
            isFindingBulbs = false
            finderNote = "This phone is not on Wi-Fi right now."
            return
        }

        finder.start(prefix: prefix) { [weak self] addresses in
            guard let self = self else { return }
            self.isFindingBulbs = false
            self.foundBulbs = addresses
            self.finderNote = addresses.isEmpty ? "No bulbs answered. Check that the bulb is on and on this Wi-Fi." : ""
            Log.line("Bulb search finished with \(addresses.count) answer(s)")
            if !addresses.isEmpty {
                self.reconnectBulb(reason: "Find my bulb found the bulb")
            }
        }
    }

    func useBulb(at address: String) {
        settings.bulbAddress = address
        Log.line("Using bulb \(address)")
    }

    private func connectBulb(reason: String = "connecting to the bulb") {
        let host = settings.bulbAddress.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return }
        lastConnectedAddress = settings.bulbAddress
        Log.line("Connecting to bulb \(host)")
        isBulbReachable = false
        connectionReady = false
        statusProbeOutstanding = false
        statusProbeSentAt = nil
        missedStatusReplies = 0
        consecutiveStatusMisses = 0
        lastReplyAt = Date()
        lastStatusRequestAt = Date()
        bulb.connect(to: host, reason: reason)
    }

    private func handleReply(_ data: Data) {
        Log.line("Bulb reply received (\(data.count) bytes)")
        let missed = missedStatusReplies
        let wasReachable = isBulbReachable
        statusProbeOutstanding = false
        statusProbeSentAt = nil
        missedStatusReplies = 0
        consecutiveStatusMisses = 0
        lastReplyAt = Date()
        isBulbReachable = true
        if !wasReachable {
            Log.line("Bulb back after \(missed) missed replies")
            if isRunning {
                sceneStart = Date()
                statusText = "Running: \(runningName)"
            } else {
                statusText = "Bulb found"
            }
        } else if !isRunning {
            statusText = "Bulb found"
        }
    }

    private func markBulbLost(missed: Int) {
        guard isBulbReachable else { return }
        isBulbReachable = false
        Log.line("Bulb lost after \(missed) missed status checks")
        statusText = "Bulb not answering, waiting"
        reconnectBulb(reason: "bulb was declared lost, waiting on a fresh connection")
    }

    // MARK: - Engine

    private func tick() {
        guard isRunning, isBulbReachable, let start = sceneStart else { return }
        let elapsed = Date().timeIntervalSince(start)
        guard let frame = ColorEngine.frame(
            colors: settings.colors,
            style: settings.style,
            speed: settings.speed,
            brightness: settings.brightness,
            elapsed: elapsed
        ) else { return }
        bulb.send(BulbCommand.setPilot(frame))
    }

    private func checkBulbStatus() {
        let now = Date()

        if statusProbeOutstanding {
            guard let sent = statusProbeSentAt else {
                statusProbeOutstanding = false
                return
            }
            guard now.timeIntervalSince(sent) >= 2.0 else { return }

            statusProbeOutstanding = false
            statusProbeSentAt = nil
            missedStatusReplies += 1
            consecutiveStatusMisses += 1
            Log.line("Status check timed out after 2s (\(consecutiveStatusMisses) in a row, \(missedStatusReplies) since the last reply)")

            if missedStatusReplies >= 4 {
                markBulbLost(missed: missedStatusReplies)
            } else if consecutiveStatusMisses >= 2 {
                reconnectBulb(reason: "\(consecutiveStatusMisses) status checks in a row got no reply")
            }
            return
        }

        let due: Bool
        if !isBulbReachable {
            due = now.timeIntervalSince(lastStatusRequestAt) >= 3.0
        } else if isRunning {
            due = now.timeIntervalSince(lastReplyAt) >= 3.0
        } else {
            due = now.timeIntervalSince(lastStatusRequestAt) >= 5.0
        }
        guard due else { return }

        if !connectionReady {
            reconnectBulb(reason: "connection was not ready before a status check")
            return
        }
        if !isBulbReachable {
            reconnectBulb(reason: "bulb is lost, checking on a fresh connection")
            return
        }
        sendStatusRequest()
    }

    private func sendStatusRequest() {
        statusProbeOutstanding = true
        statusProbeSentAt = Date()
        lastStatusRequestAt = Date()
        Log.line("Status check sent")
        bulb.send(BulbCommand.getPilot())
    }

    private func reconnectBulb(reason: String, resetMisses: Bool = false) {
        let host = settings.bulbAddress.trimmingCharacters(in: .whitespaces)
        guard !host.isEmpty else { return }
        Log.line("Fresh connection needed: \(reason)")
        connectionReady = false
        statusProbeOutstanding = false
        statusProbeSentAt = nil
        consecutiveStatusMisses = 0
        if resetMisses {
            missedStatusReplies = 0
        }
        lastReplyAt = Date()
        lastStatusRequestAt = Date()
        bulb.connect(to: host, reason: reason)
    }

    private func handleConnectionState(_ state: String) {
        connectionReady = state == "ready"
        if connectionReady && !statusProbeOutstanding {
            sendStatusRequest()
        }
    }

    private func appDidEnterBackground() {
        Log.line("App went to background (silent audio \(audioRunning ? "running" : "stopped"))")
    }

    private func appWillEnterForeground() {
        Log.line("App came back to foreground (silent audio \(audioRunning ? "running" : "stopped"))")
        reconnectBulb(reason: "app returned to foreground", resetMisses: true)
    }

    private func startTimers() {
        let engine = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            self?.tick()
        }
        RunLoop.main.add(engine, forMode: .common)
        engineTimer = engine

        let status = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            self?.checkBulbStatus()
        }
        RunLoop.main.add(status, forMode: .common)
        statusTimer = status
    }

    private func startAutoScene() {
        guard let id = settings.autoStartSceneID,
              let scene = settings.scenes.first(where: { $0.id == id }) else { return }
        runScene(scene)
    }

    // MARK: - Settings side effects

    private func settingsChanged() {
        scheduleSave()

        if settings.bulbAddress != lastConnectedAddress {
            connectBulb(reason: "bulb address changed")
        }

        updateAudio()
    }

    private func updateAudio() {
        if isRunning && settings.keepRunningInBackground {
            if !audioRunning {
                BackgroundAudio.shared.start()
                audioRunning = true
                Log.line("Silent audio running")
            }
        } else if audioRunning {
            BackgroundAudio.shared.stop()
            audioRunning = false
            Log.line("Silent audio stopped")
        }
    }

    private func scheduleSave() {
        saveWorkItem?.cancel()
        let snapshot = settings
        let item = DispatchWorkItem {
            SettingsStore.save(snapshot)
        }
        saveWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: item)
    }

    private func logError(_ message: String) {
        Log.line("error: \(message)")
    }
}
