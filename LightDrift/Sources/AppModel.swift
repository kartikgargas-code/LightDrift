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
    /// The one Main clock, shared by every bulb that follows Main.
    /// It runs while at least one Main-following bulb is on, whatever the bulb types are.
    private var mainClockStart: Date?
    /// Set while several bulb settings change at once, so the plan is applied once at the end.
    private var suppressSync = false
    /// The last plan line logged for each bulb, so an unchanged plan is not logged twice.
    private var lastPlanLine: [UUID: String] = [:]
    private var saveWorkItem: DispatchWorkItem?
    private var isInBackground = false
    private var wizScenePaused = false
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
        if settings.mode == .oneColor { return "One color" }
        if isRunning {
            return "Running: \(runningName)"
        }
        return answeringCount > 0 ? "Bulb found" : "Bulb not answering, waiting"
    }

    var bulbSummary: String {
        "\(answeringCount) of \(settings.bulbs.count) bulbs answering"
    }

    var anyBulbAnswering: Bool {
        answeringCount > 0
    }

    var scenesAreRunning: Bool { isRunning }
    var canStopScene: Bool { isRunning }

    private var answeringCount: Int {
        sessions.filter { $0.isReachable }.count
    }

    init() {
        settings = SettingsStore.load()
        observeLifecycle()
        warnAboutDuplicateAddresses()
        syncSessions()
        startKeeper()
        startOnLaunch()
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
        suppressSync = true
        settings.runIntent = .stoppedByMe
        for index in settings.bulbs.indices { settings.bulbs[index].isHeldOff = true }
        suppressSync = false
        sessions.forEach { $0.powerOff() }
        stopScene(reason: "\(source) pressed")
        syncSceneToSessions(reason: "\(source) pressed")
    }

    func stopMainScene() {
        Log.line("Stop pressed")
        suppressSync = true
        settings.runIntent = .stoppedByMe
        for index in settings.bulbs.indices where settings.bulbs[index].followsMain {
            settings.bulbs[index].isHeldOff = true
        }
        suppressSync = false
        sessions.forEach { session in
            if settings.bulbs.first(where: { $0.id == session.id })?.followsMain == true {
                session.powerOff()
            }
        }
        stopScene(reason: "Stop pressed")
        syncSceneToSessions(reason: "Stop pressed")
    }

    /// Stops the Main clock. One bulb's Off never calls this: only Stop, every bulb off, or leaving a scene.
    private func stopScene(reason: String = "scene stopped") {
        guard isRunning || mainClockStart != nil else { return }
        mainClockStart = nil
        isRunning = false
        sceneStart = nil
        runningSceneID = nil
        Log.line("main scene clock stopped (\(reason))")
    }

    func runScene(_ scene: LightScene) {
        stopScene(reason: "another scene was chosen")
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

    /// Start: every Main-following bulb is switched on, and the shared plan is applied to each at once.
    private func beginRunning(name: String) {
        runningName = name
        settings.runIntent = .runningScene
        settings.lastSceneName = name
        settings.lastSceneID = runningSceneID
        suppressSync = true
        wizScenePaused = false
        for index in settings.bulbs.indices where settings.bulbs[index].followsMain {
            settings.bulbs[index].isHeldOff = false
        }
        suppressSync = false
        mainClockStart = Date()
        driverClockStart = mainClockStart ?? Date()
        sceneStart = mainClockStart
        isRunning = true
        Log.line("main scene clock started (Start pressed)")
        for session in sessions {
            guard let bulb = settings.bulbs.first(where: { $0.id == session.id }), bulb.followsMain else { continue }
            session.update(bulb)
            session.freshConnection(reason: "Start pressed")
            session.powerOn()
        }
        syncSceneToSessions(reason: "start pressed")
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
        suppressSync = true
        settings.mode = mode
        if mode == .oneColor {
            settings.runIntent = .stoppedByMe
            runningSceneID = nil
        }
        suppressSync = false
        updateMainClock(reason: "Main: \(mode.label)")
        if mode == .oneColor {
            sessions.forEach { session in
                if let bulb = settings.bulbs.first(where: { $0.id == session.id }), bulb.followsMain && !bulb.isHeldOff {
                    session.powerOn()
                }
            }
        }
        syncSceneToSessions(reason: "Main: \(mode.label)")
        Log.line("Main: \(mode.label)")
    }

    func allOn() {
        Log.line("All on pressed")
        suppressSync = true
        for index in settings.bulbs.indices { settings.bulbs[index].isHeldOff = false }
        suppressSync = false
        updateMainClock(reason: "all bulbs on")
        sessions.forEach { $0.powerOn() }
        syncSceneToSessions(reason: "all bulbs on")
    }

    /// One bulb's power. It changes that bulb only: the shared Main clock and the other bulbs stay as they are.
    func setBulbPower(_ id: UUID, on: Bool) {
        guard let index = settings.bulbs.firstIndex(where: { $0.id == id }) else { return }
        let bulb = settings.bulbs[index]
        let name = bulb.name
        Log.line("\(name): \(on ? "On" : "Off") pressed")
        suppressSync = true
        settings.bulbs[index].isHeldOff = !on
        suppressSync = false
        updateMainClock(reason: on ? "\(name) on" : "\(name) off")
        let bulbSession = session(for: id)
        bulbSession?.update(settings.bulbs[index])
        if on {
            wizScenePaused = false
            bulbSession?.powerOn()
        } else {
            bulbSession?.powerOff()
        }
        // The plan goes out in the same step as the On press, never after another event.
        syncSceneToSessions(reason: on ? "\(name) on" : "\(name) off")
    }

    func setFollowsMain(_ id: UUID, _ follows: Bool) {
        guard let index = settings.bulbs.firstIndex(where: { $0.id == id }) else { return }
        let name = settings.bulbs[index].name
        suppressSync = true
        settings.bulbs[index].followsMain = follows
        suppressSync = false
        Log.line("\(name): follows \(follows ? "Main" : "My")")
        updateMainClock(reason: "\(name) follows \(follows ? "Main" : "My")")
        // The new plan reaches this bulb at once, whatever the other bulbs are doing.
        syncSceneToSessions(reason: "\(name) follows \(follows ? "Main" : "My")")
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
        guard !isInBackground else { return }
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
        guard !isInBackground else { return }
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

    /// One Main clock, read by every Main-following bulb. Start and stop never depend on which bulb was pressed.
    private func updateMainClock(reason: String) {
        let planColors = settings.mode == .scene ? settings.colors : [settings.mainColor]
        let anyMainOn = settings.bulbs.contains { $0.followsMain && !$0.isHeldOff }
        let shouldRun = anyMainOn && !planColors.isEmpty
        if shouldRun && mainClockStart == nil {
            mainClockStart = Date()
            driverClockStart = mainClockStart ?? Date()
            Log.line("main scene clock started (\(reason))")
        } else if !shouldRun && mainClockStart != nil {
            mainClockStart = nil
            Log.line("main scene clock stopped (\(reason))")
        }
        isRunning = mainClockStart != nil
    }

    /// The plan for one bulb. The same source feeds the WiZ driver and the Yeelight driver.
    private func planFor(bulb: BulbDevice, mainRunning: Bool) -> BulbPlan {
        if bulb.followsMain {
            let sceneMode = settings.mode == .scene
            let colors = sceneMode ? settings.colors : [settings.mainColor]
            let solid = !sceneMode
            let active = !bulb.isHeldOff && !colors.isEmpty && (solid || mainRunning)
            return BulbPlan(
                source: colors.isEmpty ? "none" : (sceneMode ? "Main scene" : "Main color"),
                colors: colors,
                style: solid ? .jump : settings.style,
                speed: solid ? 60 : settings.speed,
                brightness: settings.brightness,
                solid: solid,
                active: active
            )
        }
        let colors = bulb.ownColors
        let solid = colors.count == 1
        return BulbPlan(
            source: colors.isEmpty ? "none" : "My",
            colors: colors,
            style: solid ? .fade : bulb.ownStyle,
            speed: bulb.ownSpeed,
            brightness: bulb.ownBrightness,
            solid: solid,
            active: !bulb.isHeldOff && !colors.isEmpty
        )
    }

    private func syncSceneToSessions(reason: String = "plan changed") {
        let mainRunning = mainClockStart != nil
        for session in sessions {
            guard let bulb = settings.bulbs.first(where: { $0.id == session.id }) else { continue }
            let plan = planFor(bulb: bulb, mainRunning: mainRunning)
            let active = plan.active && !(bulb.kind == .wiz && wizScenePaused)
            logPlan(bulb: bulb, plan: plan, mainRunning: mainRunning, active: active, reason: reason)
            session.setScene(
                active: active,
                colors: plan.colors,
                style: plan.style,
                speed: plan.speed,
                brightness: plan.brightness,
                solid: plan.solid,
                clockStart: driverClockStart
            )
        }
        updateScreenAwake()
    }

    /// One line for every bulb whose plan changed, so the Log shows why a bulb sends or stays quiet.
    private func logPlan(bulb: BulbDevice, plan: BulbPlan, mainRunning: Bool, active: Bool, reason: String) {
        let willSend = active && !plan.colors.isEmpty
        let line = "plan \(bulb.name): source=\(plan.source), running=\(mainRunning ? "yes" : "no"), colors=\(plan.colors.count), will send=\(willSend ? "yes" : "no"), why=\(reason)"
        guard lastPlanLine[bulb.id] != line else { return }
        lastPlanLine[bulb.id] = line
        Log.line(line)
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
        // A bulb that comes back gets the current plan at once, whatever the other bulbs are doing.
        updateMainClock(reason: "\(session.displayName) came back")
        syncSceneToSessions(reason: "\(session.displayName) came back")
        guard !isRunning, settings.resumeLastScene, settings.runIntent == .runningScene else { return }
        Log.line("\(session.displayName): scene restarted")
        DispatchQueue.main.async { [weak self] in
            guard let self = self, !self.isRunning else { return }
            self.restoreLastScene()
        }
    }

    // MARK: - WiZ address lookup

    private func startKeeper() {
        guard keeperTimer == nil, !isInBackground else { return }
        let timer = Timer(timeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.checkLostWiZBulbs()
        }
        RunLoop.main.add(timer, forMode: .common)
        keeperTimer = timer
    }

    /// Any WiZ bulb that has not answered for 15 seconds (including one that never answered since the app
    /// started) gets one Wi-Fi scan, at most once a minute, so a bulb that moved keeps working.
    private func checkLostWiZBulbs() {
        guard !isInBackground else { return }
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
        guard !isInBackground else { return }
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
        wizScenePaused = true
        wizFinder.cancel()
        macFinder.cancel()
        yeelightFinder.cancel()
        isFindingBulbs = false
        wizScanInProgress = false
        saveWorkItem?.cancel()
        saveWorkItem = nil
        SettingsStore.save(settings)
        applySuspension()
        Log.line("background: all work stopped")
    }

    private func appWillEnterForeground() {
        isInBackground = false
        wizScenePaused = false
        driverClockStart = mainClockStart ?? Date()
        applySuspension()
        updateMainClock(reason: "app came back")
        syncSceneToSessions(reason: "app came back")
        Log.line("foreground: reconnected")
        if settings.resumeLastScene && settings.runIntent == .runningScene && !isRunning {
            restoreLastScene()
        }
    }

    // MARK: - Settings side effects

    private func settingsChanged() {
        if isInBackground {
            saveWorkItem?.cancel()
            saveWorkItem = nil
            SettingsStore.save(settings)
        } else {
            scheduleSave()
        }
        guard !suppressSync else { return }
        syncSessions()
    }

    /// No bulb work is scheduled while the app is in the background.
    private func applySuspension() {
        let suspend = isInBackground
        if suspend {
            keeperTimer?.invalidate()
            keeperTimer = nil
        } else {
            startKeeper()
        }
        sessions.forEach { $0.setSuspended(suspend) }
        updateScreenAwake()
    }

    /// The screen stays awake only while the app is open and a WiZ bulb is showing a scene or a color list.
    private func updateScreenAwake() {
        UIApplication.shared.isIdleTimerDisabled = !isInBackground && wizBulbIsShowingColors()
    }

    private func wizBulbIsShowingColors() -> Bool {
        let mainRunning = mainClockStart != nil
        return sessions.contains { session in
            guard session.kind == .wiz else { return false }
            guard let bulb = settings.bulbs.first(where: { $0.id == session.id }) else { return false }
            let plan = planFor(bulb: bulb, mainRunning: mainRunning)
            return plan.active && !plan.colors.isEmpty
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
}

/// What one bulb should show now. It is built in one place for every bulb type.
private struct BulbPlan {
    let source: String
    let colors: [BulbColor]
    let style: ColorStyle
    let speed: Double
    let brightness: Double
    let solid: Bool
    let active: Bool
}
