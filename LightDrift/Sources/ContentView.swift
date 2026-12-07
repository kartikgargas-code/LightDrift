import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var model = AppModel()

    var body: some View {
        TabView {
            BulbsTab(model: model)
                .tabItem { Label("Bulbs", systemImage: "lightbulb.fill") }
            MainTab(model: model)
                .tabItem { Label("Main", systemImage: "slider.horizontal.3") }
            SettingsTab(model: model)
                .tabItem { Label("Settings", systemImage: "gearshape.fill") }
        }
    }
}

// MARK: - Bulbs tab

struct BulbsTab: View {
    @ObservedObject var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                buildLine
                allPowerSection
                bulbSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Bulbs")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    EditButton()
                }
            }
        }
    }

    private var buildLine: some View {
        Section {
            HStack {
                Spacer()
                Text(BuildInfo.label)
                    .font(.caption)
                    .foregroundColor(.secondary)
                Spacer()
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
    }

    private var allPowerSection: some View {
        Section("Control") {
            HStack {
                Button("All on") { model.allOn() }
                    .buttonStyle(.borderedProminent)
                Spacer()
                Button("All off", role: .destructive) { model.turnOff(source: "All off") }
                    .buttonStyle(.bordered)
            }
        }
    }

    private var bulbSection: some View {
        Section {
            ForEach(model.settings.bulbs) { bulb in
                BulbRow(model: model, bulb: bulb)
            }
            .onDelete { offsets in
                model.deleteBulbs(at: offsets)
            }

            if model.settings.bulbs.count < 6 {
                NavigationLink {
                    AddBulbView(model: model)
                } label: {
                    Label("Add bulb", systemImage: "plus.circle")
                }
            }

            NavigationLink {
                BulbFinderView(model: model)
            } label: {
                Label("Find my bulb", systemImage: "wifi")
            }
        } header: {
            HStack {
                Text("Bulbs")
                Spacer()
                Text("\(model.settings.bulbs.count) of 6")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        } footer: {
            Text("Your phone and the bulbs must be on the same Wi-Fi. Swipe a bulb to remove it.")
        }
    }
}

// MARK: - Main tab

struct MainTab: View {
    @ObservedObject var model: AppModel
    @State private var showSceneNamePrompt = false
    @State private var newSceneName = ""

    var body: some View {
        NavigationStack {
            List {
                powerSection
                modeSection
                if model.settings.mode == .oneColor {
                    oneColorSection
                }
                brightnessSection
                if model.settings.mode == .scene {
                    speedSection
                    styleSection
                    colorSection
                    sceneSection
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Main")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    EditButton()
                }
            }
            .alert("Name this scene", isPresented: $showSceneNamePrompt) {
                TextField("Scene name", text: $newSceneName)
                Button("Save") {
                    model.saveScene(named: newSceneName)
                    newSceneName = ""
                }
                Button("Cancel", role: .cancel) {
                    newSceneName = ""
                }
            }
        }
    }

    private var powerSection: some View {
        Section("Control") {
            HStack {
                Button("Start") { model.turnOn() }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.settings.colors.isEmpty)
                Spacer()
                Button("Stop") { model.stopMainScene() }
                    .buttonStyle(.bordered)
                    .disabled(!model.canStopScene)
            }
        }
    }

    private var modeSection: some View {
        Section("Mode") {
            Picker("Mode", selection: Binding(
                get: { model.settings.mode },
                set: { model.setMode($0) }
            )) {
                ForEach(ControlMode.allCases) { mode in Text(mode.label).tag(mode) }
            }
            .pickerStyle(.segmented)
        }
    }

    private var oneColorSection: some View {
        Section("One color") {
            ColorPicker("Color", selection: model.mainColorBinding, supportsOpacity: false)
        }
    }

    private var brightnessSection: some View {
        Section("Brightness") {
            HStack {
                Text("How bright")
                Spacer()
                Text("\(Int(model.settings.brightness))%")
                    .foregroundColor(.secondary)
            }
            Slider(
                value: Binding(
                    get: { model.settings.brightness },
                    set: { model.settings.brightness = $0 }
                ),
                in: 10...100,
                step: 1
            )
        }
    }

    private var speedSection: some View {
        Section("Speed") {
            HStack {
                Text("Time for each color")
                Spacer()
                Text("\(Int(model.settings.speed)) sec")
                    .foregroundColor(.secondary)
            }
            Slider(
                value: Binding(
                    get: { model.settings.speed },
                    set: { model.settings.speed = $0 }
                ),
                in: 2...60,
                step: 1
            )
        }
    }

    private var styleSection: some View {
        Section {
            StyleSelector(style: Binding(
                get: { model.settings.style },
                set: { model.settings.style = $0 }
            ))

            Text(model.settings.style.detail)
                .font(.footnote)
                .foregroundColor(.secondary)
        } header: {
            Text("Style")
        }
    }

    private var colorSection: some View {
        Section {
            ForEach(model.settings.colors) { color in
                ColorRow(binding: model.colorBinding(for: color.id))
            }
            .onDelete { offsets in
                model.deleteColors(at: offsets)
            }
            .onMove { source, destination in
                model.moveColors(from: source, to: destination)
            }

            if model.settings.colors.count < 12 {
                Button {
                    model.addColor()
                } label: {
                    Label("Add a color", systemImage: "plus.circle")
                }
            }
        } header: {
            HStack {
                Text("Colors")
                Spacer()
                Text("\(model.settings.colors.count) of 12")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        } footer: {
            Text("Drag a color up or down to change the order. The bulb follows them in this order.")
        }
    }

    private var sceneSection: some View {
        Section {
            if model.settings.scenes.isEmpty {
                Text("No saved scenes yet.")
                    .foregroundColor(.secondary)
            }

            ForEach(model.settings.scenes) { scene in
                SceneRow(model: model, scene: scene)
            }
            .onDelete { offsets in
                model.deleteScenes(at: offsets)
            }

            Button {
                newSceneName = ""
                showSceneNamePrompt = true
            } label: {
                Label("Save this look as a scene", systemImage: "square.and.arrow.down")
            }
            .disabled(model.settings.scenes.count >= 10)
        } header: {
            HStack {
                Text("Scenes")
                Spacer()
                Text("\(model.settings.scenes.count) of 10")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        } footer: {
            Text("Tap a scene to start it. The star makes it start by itself when you open the app.")
        }
    }
}

// MARK: - Settings tab

struct SettingsTab: View {
    @ObservedObject var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                backgroundSection
                logSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Settings")
        }
    }

    private var backgroundSection: some View {
        Section {
            Toggle(
                "Resume last scene",
                isOn: Binding(
                    get: { model.settings.resumeLastScene },
                    set: { model.settings.resumeLastScene = $0 }
                )
            )

            Toggle(
                "Keep running in background",
                isOn: Binding(
                    get: { model.settings.keepRunningInBackground },
                    set: { model.settings.keepRunningInBackground = $0 }
                )
            )
        } header: {
            Text("Background")
        } footer: {
            Text("Scenes can keep changing after you lock the phone. Resume last scene brings a scene back after a bulb is switched off and on at the wall.")
        }
    }

    private var logSection: some View {
        Section {
            NavigationLink {
                LogView()
            } label: {
                Label("Log", systemImage: "doc.text")
            }
        }
    }
}
