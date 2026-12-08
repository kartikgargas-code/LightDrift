import Combine
import Foundation
import SwiftUI
import UIKit

/// Carries the fast-changing per-bulb live state (answering, on/off) without republishing the whole app model.
/// Only the small power control listens to it, so scrolling screens are never rebuilt while a bulb reports in.
final class BulbLiveStatus: ObservableObject {
    func refresh() {
        objectWillChange.send()
    }
}

final class AppModel: ObservableObject {
    let live = BulbLiveStatus()

    @Published var settings: AppSettings {
        didSet { settingsChanged() }
    }
    @Published var isRunning = false
    @Published var runningSceneID: UUID?
    @Published var foundBulbs: [WiZFound] = []
    @Published var isFindingBulbs = false
    @Published var finderNote = ""
    @Published var finderKind: BulbKind = .wiz
    @Published private(set) var sessions: [BulbSession] = []

    private let wizFinder = BulbFinder()
    private let macFinder = BulbFinder()
    private let yeelightFinder = YeelightFinder()
    private var sceneStart: Date?
    private var driverClockStart = Date()
    private var runningName = "My colors"
    private var manuallyRunningBulbs = Set<UUID>()
    private var saveWorkItem: DispatchWorkItem?
    private var audioRunning = false
    private var audioInterrupted = false
    private var audioReason = "app started"
    private var isInBackground = false
    private var audioIdleSince = Date.distantPast
    private var lastAudioChangeAt = Date.distantPast
    private let audioIdleGrace: TimeInterval = 60
    private let audioMinimumGap: TimeInterval = 60
    private var keeperTimer: Timer?
    private var wizScanInProgress = false
    private var lastWizScanAt = Date.distantPast
    private var cancellables = Set<AnyCancellable>()
    private var backgroundObserver: NSObjectProtocol?
    private var foregroundObserver: NSObjectProtocol?

    var statusText: String {
        if settings.bulbs.isEmpty {
            return "Add a bulb to get started"
        }
        if isRunning {
            return "Running: \(runningName)"
        }
        if settings.mode == .oneColor { return "One color" }
        return answeringCount > 0 ? "Bulb found" : "Bulb not answering, waiting"
    }

    var bulbSummary: String {
        "\(answeringCount) of \(settings.bulbs.count) bulbs answering"
    }

    var anyBulbAnswering: Bool {
        answeringCount > 0
    }

    var scenesAreRunning: Bool { isRunning }
    var canStopScene: Bool { isRunning || !manuallyRunningBulbs.isEmpty }

    private var answeringCount: Int {
        sessions.filter { $0.isReachable }.count
    }

    init() {
        settings = SettingsStore.load()
        BackgroundAudio.shared.onInterruption = { [weak self] began in
            self?.audioInterruption(began: began)
        }
        observeLifecycle()
        warnAboutDuplicateAddresses()
        syncSessions()
        startKeeper()
        startOnLaunch()
        updateAudio(reason: "app started")
    }

    deinit {
        keeperTimer?.invalidate()
        saveWorkItem?.cancel()
        if let observer = backgroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        if let observer = foregroundObserver {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func session(for id: UUID) -> BulbSession? {
        sessions.first { $0.id == id }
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
        guard !settings.colors.isEmpty, !settings.bulbs.isEmpty else { return }
        beginRunning(name: currentSceneName)
    }

    func turnOff(source: String = "Off") {
        Log.line("\(source) pressed")
        stopScene()
        manuallyRunningBulbs.removeAll()
        settings.runIntent = .stoppedByMe
        for index in settings.bulbs.indices { settings.bulbs[index].isHeldOff = true }
        sessions.forEach { $0.powerOff() }
        updateAudio()
    }

    func stopMainScene() {
        Log.line("Stop pressed")
        stopScene()
        manuallyRunningBulbs.removeAll()
        settings.runIntent = .stoppedByMe
        for index in settings.bulbs.indices where settings.bulbs[index].followsMain {
            settings.bulbs[index].isHeldOff = true
        }
        sessions.forEach { session in
            if settings.bulbs.first(where: { $0.id == session.id })?.followsMain == true {
                session.powerOff()
            }
        }
    }

    private func stopScene() {
        guard isRunning else { return }
        isRunning = false
        sceneStart = nil
        runningSceneID = nil
        syncSceneToSessions()
        Log.line("scene stopped: \(runningName)")
        updateAudio()
    }

    func runScene(_ scene: LightScene) {
        stopScene()
        settings.mode = .scene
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
        let requestedSceneID = runningSceneID
        stopScene()
        runningSceneID = requestedSceneID
        runningName = name
        manuallyRunningBulbs.removeAll()
        isRunning = true
        sceneStart = Date()
        driverClockStart = sceneStart ?? Date()
        settings.runIntent = .runningScene
        settings.lastSceneName = name
        settings.lastSceneID = runningSceneID
        updateAudio()
        for index in settings.bulbs.indices where settings.bulbs[index].followsMain {
            settings.bulbs[index].isHeldOff = false
        }
        sessions.forEach { session in
            if settings.bulbs.first(where: { $0.id == session.id })?.followsMain == true {
                session.freshConnection(reason: "Start pressed")
                session.powerOn()
            }
        }
        syncSceneToSessions()
        Log.line("scene started: \(name)")
    }

    private func startOnLaunch() {
        guard settings.mode == .scene else { return }
        if let id = settings.autoStartSceneID,
           let scene = settings.scenes.first(where: { $0.id == id }) {
            runScene(scene)
            return
        }
        guard settings.resumeLastScene, settings.runIntent == .runningScene else { return }
        restoreLastScene()
    }

    private func restoreLastScene() {
        if let id = settings.lastSceneID,
           let scene = settings.scenes.first(where: { $0.id == id }) {
            Log.line("Resuming scene \(scene.name)")
            runScene(scene)
            return
        }
        guard !settings.colors.isEmpty else { return }
        let name = settings.lastSceneName.isEmpty ? "My colors" : settings.lastSceneName
        Log.line("Resuming scene \(name)")
        beginRunning(name: name)
    }

    func setMode(_ mode: ControlMode) {
        if mode == .oneColor {
            stopScene()
            manuallyRunningBulbs.removeAll()
            settings.runIntent = .stoppedByMe
            driverClockStart = Date()
        }
        settings.mode = mode
        if mode == .oneColor {
            sessions.forEach { session in
                if let bulb = settings.bulbs.first(where: { $0.id == session.id }), bulb.followsMain && !bulb.isHeldOff {
                    session.powerOn()
                }
            }
        }
        Log.line("Main: \(mode.label)")
    }

    func allOn() {
        Log.line("All on pressed")
        for index in settings.bulbs.indices { settings.bulbs[index].isHeldOff = false }
        if settings.mode == .scene {
            sessions.forEach { session in
                if settings.bulbs.first(where: { $0.id == session.id })?.followsMain == false {
                    session.powerOn()
                }
            }
            if settings.colors.isEmpty {
                sessions.forEach { session in
                    if settings.bulbs.first(where: { $0.id == session.id })?.followsMain == true {
                        session.powerOn()
                    }
                }
            } else {
                turnOn()
            }
        } else {
            sessions.forEach { $0.powerOn() }
            syncSceneToSessions()
        }
    }

    func setBulbPower(_ id: UUID, on: Bool) {
        guard let index = settings.bulbs.firstIndex(where: { $0.id == id }) else { return }
        let name = settings.bulbs[index].name
        Log.line("\(name): \(on ? "On" : "Off") pressed")
        settings.bulbs[index].isHeldOff = !on
        if on {
            if settings.mode == .scene && settings.bulbs[index].followsMain && !isRunning {
                driverClockStart = Date()
                manuallyRunningBulbs.insert(id)
            }
            session(for: id)?.powerOn()
        } else {
            manuallyRunningBulbs.remove(id)
            session(for: id)?.powerOff()
        }
        syncSceneToSessions()
        updateAudio(reason: "bulb power changed")
    }

    func setFollowsMain(_ id: UUID, _ follows: Bool) {
        guard let index = settings.bulbs.firstIndex(where: { $0.id == id }) else { return }
        settings.bulbs[index].followsMain = follows
        Log.line("\(settings.bulbs[index].name): follows \(follows ? "Main" : "My")")
    }

    var mainColorBinding: Binding<Color> {
        Binding(get: { self.settings.mainColor.color }, set: { self.settings.mainColor.update(from: $0) })
    }

    func ownColorBinding(for id: UUID, colorID: UUID) -> Binding<Color> {
        Binding(
            get: { self.settings.bulbs.first(where: { $0.id == id })?.ownColors.first(where: { $0.id == colorID })?.color ?? .white },
            set: { color in
                guard let bulbIndex = self.settings.bulbs.firstIndex(where: { $0.id == id }),
                      let colorIndex = self.settings.bulbs[bulbIndex].ownColors.firstIndex(where: { $0.id == colorID }) else { return }
                self.settings.bulbs[bulbIndex].ownColors[colorIndex].update(from: color)
            }
        )
    }

    func addOwnColor(for id: UUID) {
        guard let index = settings.bulbs.firstIndex(where: { $0.id == id }), settings.bulbs[index].ownColors.count < 12 else { return }
        let last = settings.bulbs[index].ownColors.last
        settings.bulbs[index].ownColors.append(BulbColor(red: last?.red ?? 255, green: last?.green ?? 0, blue: last?.blue ?? 0))
    }

    func deleteOwnColors(for id: UUID, at offsets: IndexSet) {
        guard let index = settings.bulbs.firstIndex(where: { $0.id == id }) else { return }
        settings.bulbs[index].ownColors.remove(atOffsets: offsets)
    }

    func moveOwnColors(for id: UUID, from source: IndexSet, to destination: Int) {
        guard let index = settings.bulbs.firstIndex(where: { $0.id == id }) else { return }
        settings.bulbs[index].ownColors.move(fromOffsets: source, toOffset: destination)
    }

    func ownStyleBinding(for id: UUID) -> Binding<ColorStyle> {
        Binding(
            get: { self.settings.bulbs.first(where: { $0.id == id })?.ownStyle ?? .fade },
            set: { style in
                guard let index = self.settings.bulbs.firstIndex(where: { $0.id == id }) else { return }
                self.settings.bulbs[index].ownStyle = style
            }
        )
    }

    func ownSpeedBinding(for id: UUID) -> Binding<Double> {
        Binding(
            get: { self.settings.bulbs.first(where: { $0.id == id })?.ownSpeed ?? 10 },
            set: { value in
                guard let index = self.settings.bulbs.firstIndex(where: { $0.id == id }) else { return }
                self.settings.bulbs[index].ownSpeed = value
            }
        )
    }

    func ownBrightnessBinding(for id: UUID) -> Binding<Double> {
        Binding(
            get: { self.settings.bulbs.first(where: { $0.id == id })?.ownBrightness ?? 100 },
            set: { value in
                guard let index = self.settings.bulbs.firstIndex(where: { $0.id == id }) else { return }
                self.settings.bulbs[index].ownBrightness = value
            }
        )
    }

    // MARK: - Colors

    func addColor() {
        guard settings.colors.count < 12 else { return }
        let last = settings.colors.last
        settings.colors.append(BulbColor(red: last?.red ?? 255, green: last?.green ?? 0, blue: last?.blue ?? 0))
    }

    func deleteColors(at offsets: IndexSet) {
        settings.colors.remove(atOffsets: offsets)
    }

    func moveColors(from source: IndexSet, to destination: Int) {
        settings.colors.move(fromOffsets: source, toOffset: destination)
    }

    func deleteColor(id: UUID) {
        settings.colors.removeAll { $0.id == id }
    }

    func duplicateColor(id: UUID) {
        guard settings.colors.count < 12,
              let index = settings.colors.firstIndex(where: { $0.id == id }) else { return }
        let source = settings.colors[index]
        settings.colors.insert(BulbColor(red: source.red, green: source.green, blue: source.blue), at: index + 1)
    }

    func moveColor(id: UUID, by offset: Int) {
        guard let index = settings.colors.firstIndex(where: { $0.id == id }) else { return }
        let target = index + offset
        guard settings.colors.indices.contains(target) else { return }
        settings.colors.swapAt(index, target)
    }

    func deleteOwnColor(for id: UUID, colorID: UUID) {
        guard let index = settings.bulbs.firstIndex(where: { $0.id == id }) else { return }
        settings.bulbs[index].ownColors.removeAll { $0.id == colorID }
    }

    func duplicateOwnColor(for id: UUID, colorID: UUID) {
        guard let index = settings.bulbs.firstIndex(where: { $0.id == id }),
              settings.bulbs[index].ownColors.count < 12,
              let colorIndex = settings.bulbs[index].ownColors.firstIndex(where: { $0.id == colorID }) else { return }
        let source = settings.bulbs[index].ownColors[colorIndex]
        settings.bulbs[index].ownColors.insert(BulbColor(red: source.red, green: source.green, blue: source.blue), at: colorIndex + 1)
    }

    func moveOwnColor(for id: UUID, colorID: UUID, by offset: Int) {
        guard let index = settings.bulbs.firstIndex(where: { $0.id == id }),
              let colorIndex = settings.bulbs[index].ownColors.firstIndex(where: { $0.id == colorID }) else { return }
        let target = colorIndex + offset
        guard settings.bulbs[index].ownColors.indices.contains(target) else { return }
        settings.bulbs[index].ownColors.swapAt(colorIndex, target)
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
        if let lastID = settings.lastSceneID, removedIDs.contains(lastID) {
            settings.lastSceneID = nil
        }
    }

    func toggleAutoStart(_ id: UUID) {
        settings.autoStartSceneID = settings.autoStartSceneID == id ? nil : id
    }

    // MARK: - Bulbs

    @discardableResult
    func addBulb(name: String, address: String, kind: BulbKind) -> String? {
        guard settings.bulbs.count < 6 else { return "You can have up to 6 bulbs." }
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return "Type the bulb's address first." }
        if let existing = settings.bulbs.first(where: { $0.address.trimmingCharacters(in: .whitespaces) == trimmed }) {
            Log.line("Not adding \(name): \(existing.name) already uses \(trimmed)")
            return "Already in your list: \(existing.name)"
        }
        let bulb = BulbDevice(name: name, address: trimmed, kind: kind)
        settings.bulbs.append(bulb)
        Log.line("Added bulb \(name) (\(kind.label) at \(trimmed))")
        return nil
    }

    private func warnAboutDuplicateAddresses() {
        var firstNamed: [String: String] = [:]
        for bulb in settings.bulbs {
            let key = bulb.address.trimmingCharacters(in: .whitespaces)
            guard !key.isEmpty else { continue }
            if let first = firstNamed[key] {
                Log.line("WARNING: \(first) and \(bulb.name) both use the address \(key)")
            } else {
                firstNamed[key] = bulb.name
            }
        }
    }

    func deleteBulbs(at offsets: IndexSet) {
        let removed = offsets.map { settings.bulbs[$0] }
        settings.bulbs.remove(atOffsets: offsets)
        for bulb in removed {
            Log.line("Removed bulb \(bulb.name)")
        }
    }

    func setInScene(_ id: UUID, _ on: Bool) {
        guard let index = settings.bulbs.firstIndex(where: { $0.id == id }) else { return }
        settings.bulbs[index].isInScene = on
        Log.line("\(settings.bulbs[index].name): \(on ? "in" : "out of") the scene")
    }

    func setBulbAddress(_ id: UUID, _ address: String) {
        guard let index = settings.bulbs.firstIndex(where: { $0.id == id }) else { return }
        settings.bulbs[index].address = address.trimmingCharacters(in: .whitespaces)
    }

    func findBulbs() {
        guard !isFindingBulbs else { return }
        guard let prefix = NetworkInfo.subnetPrefix() else {
            isFindingBulbs = false
            foundBulbs = []
            finderNote = "This phone is not on Wi-Fi right now."
            return
        }

        isFindingBulbs = true
        foundBulbs = []
        finderNote = "Looking around your Wi-Fi…"
        let kind = finderKind
        Log.line("Looking for \(kind.label) bulbs")

        switch kind {
        case .wiz:
            wizFinder.start(prefix: prefix) { [weak self] found in
                guard let self = self else { return }
                self.finishFind(found: found, kind: .wiz)
            }
        case .yeelight:
            yeelightFinder.start(prefix: prefix) { [weak self] addresses in
                guard let self = self else { return }
                self.finishFind(found: addresses.map { WiZFound(address: $0, mac: nil) }, kind: .yeelight)
            }
        }
    }

    private func finishFind(found: [WiZFound], kind: BulbKind) {
        isFindingBulbs = false
        foundBulbs = found
        let addresses = found.map { $0.address }
        finderNote = addresses.isEmpty ? "No \(kind.label) bulbs answered. Check that the bulb is on and on this Wi-Fi." : ""
        Log.line("\(kind.label) search finished with \(addresses.count) answer(s)")
        for bulb in found {
            Log.line("Found \(kind.label) bulb at \(bulb.address), MAC \(bulb.mac ?? "unknown")")
        }
        guard !addresses.isEmpty else { return }
        for session in sessions where session.kind == kind && addresses.contains(session.address) {
            session.freshConnection(reason: "Find my bulb found the bulb")
        }
    }

    /// Tapping a found bulb adds it, or moves the bulb already carrying that MAC or address onto the fresh answer.
    @discardableResult
    func useFoundBulb(_ found: WiZFound, kind: BulbKind) -> Bool {
        let address = found.address.trimmingCharacters(in: .whitespaces)
        let mac = found.mac?.trimmingCharacters(in: .whitespaces)
        Log.line("Chose \(kind.label) bulb at \(address), MAC \(mac ?? "unknown")")

        if let mac = mac, !mac.isEmpty,
           let index = settings.bulbs.firstIndex(where: { ($0.mac ?? "").lowercased() == mac.lowercased() }) {
            let name = settings.bulbs[index].name
            Log.line("\(name): updating to \(address), MAC \(mac)")
            settings.bulbs[index].address = address
            settings.bulbs[index].mac = mac
            return true
        }

        if let index = settings.bulbs.firstIndex(where: { $0.address.trimmingCharacters(in: .whitespaces) == address }) {
            let name = settings.bulbs[index].name
            Log.line("\(name): updating its MAC at \(address) to \(mac ?? "unknown")")
            if let mac = mac, !mac.isEmpty { settings.bulbs[index].mac = mac }
            return true
        }

        guard settings.bulbs.count < 6 else {
            Log.line("Not adding the bulb at \(address): the list is full")
            return false
        }
        settings.bulbs.append(BulbDevice(name: "\(kind.label) bulb", address: address, kind: kind, mac: mac))
        Log.line("Added \(kind.label) bulb at \(address), MAC \(mac ?? "unknown")")
        return true
    }

    // MARK: - Session plumbing

    private func syncSessions() {
        var kept: [BulbSession] = []
        for bulb in settings.bulbs {
            if let existing = sessions.first(where: { $0.id == bulb.id && $0.kind == bulb.kind }) {
                existing.update(bulb)
                kept.append(existing)
            } else {
                let session = BulbSession(device: bulb)
                wire(session)
                kept.append(session)
            }
        }

        let sameSessions = kept.count == sessions.count
            && zip(kept, sessions).allSatisfy { pair in pair.0 === pair.1 }
        if !sameSessions {
            for session in sessions where !kept.contains(where: { $0 === session }) {
                session.stop()
            }
            sessions = kept
        }

        syncSceneToSessions()
        applySuspension()
    }

    private func wire(_ session: BulbSession) {
        session.onLost = { [weak self] lost in
            self?.bulbWentLost(lost)
        }
        session.onBack = { [weak self] back in
            self?.bulbCameBack(back)
        }
        session.onDeviceChanged = { [weak self] device in
            self?.storeDevice(device)
        }
        session.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.live.refresh()
            }
            .store(in: &cancellables)
    }

    private func syncSceneToSessions() {
        for session in sessions {
            guard let bulb = settings.bulbs.first(where: { $0.id == session.id }) else { continue }
            let bulbColors = bulb.followsMain ? (settings.mode == .scene ? settings.colors : [settings.mainColor]) : bulb.ownColors
            let solid = bulb.followsMain ? settings.mode == .oneColor : bulbColors.count == 1
            let active = !bulbColors.isEmpty && (!bulb.followsMain || settings.mode == .oneColor || isRunning || manuallyRunningBulbs.contains(session.id))
            session.setScene(
                active: active,
                colors: bulbColors,
                style: bulb.followsMain ? (solid ? .jump : settings.style) : (solid ? .fade : bulb.ownStyle),
                speed: bulb.followsMain ? (solid ? 60 : settings.speed) : bulb.ownSpeed,
                brightness: bulb.followsMain ? settings.brightness : bulb.ownBrightness,
                solid: solid,
                clockStart: driverClockStart
            )
        }
    }

    func flushPendingFlows() {
        sessions.forEach { $0.flushPendingFlow() }
    }

    private func storeDevice(_ device: BulbDevice) {
        guard let index = settings.bulbs.firstIndex(where: { $0.id == device.id }) else { return }
        guard settings.bulbs[index].mac != device.mac else { return }
        settings.bulbs[index].mac = device.mac
    }

    private func bulbWentLost(_ session: BulbSession) {
        Log.line("\(session.displayName): still checking every 3 seconds")
    }

    private func bulbCameBack(_ session: BulbSession) {
        if isRunning {
            let enabled = settings.bulbs.first(where: { $0.id == session.id })?.followsMain ?? false
            if enabled {
                Log.line("\(session.displayName): scene restarted")
            }
            return
        }
        guard settings.resumeLastScene, settings.runIntent == .runningScene else { return }
        Log.line("\(session.displayName): scene restarted")
        DispatchQueue.main.async { [weak self] in
            guard let self = self, !self.isRunning else { return }
            self.restoreLastScene()
        }
    }

    // MARK: - WiZ address lookup

    private func startKeeper() {
        guard keeperTimer == nil else { return }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.checkLostWiZBulbs()
            self?.pumpAudio()
        }
        RunLoop.main.add(timer, forMode: .common)
        keeperTimer = timer
    }

    /// Any WiZ bulb that has not answered for 15 seconds (including one that never answered since the app
    /// started) gets one Wi-Fi scan, at most once a minute, so a bulb that moved keeps working.
    private func checkLostWiZBulbs() {
        let now = Date()
        let lost = sessions.filter { session in
            session.kind == .wiz && !session.isHeldOffByMe && now.timeIntervalSince(session.lastHeardAt) >= 15
        }
        guard !lost.isEmpty else { return }
        guard !wizScanInProgress else { return }
        guard now.timeIntervalSince(lastWizScanAt) >= 60 else { return }
        guard let prefix = NetworkInfo.subnetPrefix() else { return }

        wizScanInProgress = true
        lastWizScanAt = now
        let lostIDs = lost.map { $0.id }
        Log.line("\(lost.count) WiZ bulb(s) have not answered for 15 seconds, scanning the Wi-Fi")
        macFinder.start(prefix: prefix) { [weak self] found in
            guard let self = self else { return }
            self.wizScanInProgress = false
            self.resolveLostWiZBulbs(found: found, lostIDs: lostIDs)
        }
    }

    private func resolveLostWiZBulbs(found: [WiZFound], lostIDs: [UUID]) {
        let otherAddresses = Set(settings.bulbs
            .filter { !lostIDs.contains($0.id) }
            .map { $0.address.trimmingCharacters(in: .whitespaces) })
        var addressMoved = false

        for id in lostIDs {
            guard let index = settings.bulbs.firstIndex(where: { $0.id == id }) else { continue }
            let name = settings.bulbs[index].name
            let savedAddress = settings.bulbs[index].address.trimmingCharacters(in: .whitespaces)
            let savedMAC = settings.bulbs[index].mac?.trimmingCharacters(in: .whitespaces) ?? ""

            var answer: WiZFound?
            var how = ""

            if !savedMAC.isEmpty {
                answer = found.first { ($0.mac ?? "").lowercased() == savedMAC.lowercased() }
                how = "found by MAC"
                if answer == nil {
                    Log.line("\(name): the scan heard nothing from MAC \(savedMAC)")
                }
            } else if found.count == 1, let only = found.first {
                if otherAddresses.contains(only.address.trimmingCharacters(in: .whitespaces)) {
                    Log.line("\(name): the only bulb found at \(only.address) belongs to another bulb")
                } else {
                    answer = only
                    how = "only bulb found"
                }
            } else if found.isEmpty {
                Log.line("\(name): the scan found no WiZ bulb")
            } else {
                Log.line("\(name): no saved MAC and \(found.count) WiZ bulbs answered, so its address was left alone")
            }

            guard let answer = answer else { continue }
            let newAddress = answer.address.trimmingCharacters(in: .whitespaces)
            var newMAC = answer.mac
            if newMAC == nil, !savedMAC.isEmpty { newMAC = savedMAC }

            settings.bulbs[index].address = newAddress
            if let newMAC = newMAC, !newMAC.isEmpty {
                settings.bulbs[index].mac = newMAC
            }

            if newAddress != savedAddress {
                addressMoved = true
                Log.line("\(name): address changed \(savedAddress) -> \(newAddress) (\(how))")
            } else {
                Log.line("\(name): still at \(newAddress) (\(how))")
                session(for: id)?.freshConnection(reason: "the bulb answered the address scan")
            }
        }

        if addressMoved && isRunning {
            Log.line("scene restarting on the new address")
            beginRunning(name: runningName)
        }
    }

    // MARK: - App lifecycle

    private func observeLifecycle() {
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
    }

    private func appDidEnterBackground() {
        isInBackground = true
        updateAudio(reason: "app went to background")
        applySuspension()
        Log.line("App went to background (silent audio \(audioRunning ? "running" : "stopped"))")
    }

    private func appWillEnterForeground() {
        isInBackground = false
        updateAudio(reason: "app returned to foreground")
        applySuspension()
        Log.line("App came back to foreground (silent audio \(audioRunning ? "running" : "stopped"))")
        sessions.forEach { $0.freshConnection(reason: "app returned to foreground") }
        if settings.resumeLastScene && settings.runIntent == .runningScene && !isRunning {
            restoreLastScene()
        }
    }

    // MARK: - Settings side effects

    private func settingsChanged() {
        scheduleSave()
        syncSessions()
        updateAudio()
    }

    // MARK: - Silent audio
    //
    // The audio session exists only so a WiZ bulb can be driven while the app is in the background.
    // It is configured once (playback, mixed with other apps) and never re-configured, so another app
    // that keeps its own silent loop — an alarm app, for example — is never interrupted.
    // A Yeelight bulb never needs it: its flow runs on the bulb itself.

    private func audioInterruption(began: Bool) {
        if began {
            audioInterrupted = true
            audioRunning = false
            Log.line("Silent audio paused: another app is using audio")
            return
        }
        audioInterrupted = false
        Log.line("Audio interruption ended")
        guard audioIsNeeded() else { return }
        lastAudioChangeAt = Date()
        audioRunning = BackgroundAudio.shared.start()
        Log.line(audioRunning
            ? "Silent audio started: resumed once after the interruption"
            : "Silent audio could not resume after the interruption")
    }

    private func updateAudio(reason: String = "settings changed") {
        audioReason = reason
        pumpAudio()
    }

    /// A WiZ bulb needs the app only while it is running a scene or a color list, or while a resume
    /// is pending. Nothing about a Yeelight bulb needs it. The switch must be on, and it is off on a
    /// fresh install, so a session is never even activated until he asks for it.
    private func audioIsNeeded() -> Bool {
        guard settings.keepRunningInBackground else { return false }
        // Only a WiZ bulb that is switched on can need the app. One that is held off cannot.
        let awakeWiZ = settings.bulbs.filter { $0.kind == .wiz && !$0.isHeldOff }
        guard !awakeWiZ.isEmpty else { return false }
        let driving = awakeWiZ.contains { bulb in
            if bulb.followsMain {
                guard isRunning || manuallyRunningBulbs.contains(bulb.id) else { return false }
                return !settings.colors.isEmpty
            }
            return bulb.ownColors.count > 1
        }
        if driving { return true }
        // A resume only counts when there is a bulb it could actually drive.
        return settings.resumeLastScene && settings.runIntent == .runningScene
    }

    /// Runs about once a second. Starts the loop only when a WiZ bulb needs the app, keeps it running
    /// until nothing has needed it for 60 seconds, and makes at most one start or stop a minute.
    private func pumpAudio() {
        guard !audioInterrupted else { return }
        let now = Date()
        let needed = audioIsNeeded()
        if needed {
            audioIdleSince = .distantPast
        } else if audioIdleSince == .distantPast {
            audioIdleSince = now
        }
        if needed {
            guard !audioRunning else { return }
            guard now.timeIntervalSince(lastAudioChangeAt) >= audioMinimumGap else { return }
            lastAudioChangeAt = now
            if BackgroundAudio.shared.start() {
                audioRunning = true
                Log.line("Silent audio started: \(audioReason)")
            } else {
                audioRunning = false
                Log.line("Silent audio could not start, trying again in a minute")
            }
            applySuspension()
            return
        }
        guard audioRunning else { return }
        guard audioIdleSince != .distantPast else { return }
        guard now.timeIntervalSince(audioIdleSince) >= audioIdleGrace else { return }
        guard now.timeIntervalSince(lastAudioChangeAt) >= audioMinimumGap else { return }
        lastAudioChangeAt = now
        BackgroundAudio.shared.stop()
        audioRunning = false
        Log.line("Silent audio stopped: nothing needs it")
        applySuspension()
    }

    /// In the background with no silent audio the app sends nothing and keeps no timers.
    private func applySuspension() {
        let suspend = isInBackground && !audioRunning
        if suspend {
            keeperTimer?.invalidate()
            keeperTimer = nil
        } else {
            startKeeper()
        }
        sessions.forEach { $0.setSuspended(suspend) }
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
}
