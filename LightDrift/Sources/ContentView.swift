import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var model = AppModel()
    @State private var showFinder = false
    @State private var showSceneNamePrompt = false
    @State private var newSceneName = ""

    var body: some View {
        NavigationStack {
            List {
                buildLine
                statusSection
                powerSection
                brightnessSection
                speedSection
                styleSection
                colorSection
                sceneSection
                bulbSection
                backgroundSection
                logSection
            }
            .listStyle(.insetGrouped)
            .navigationTitle("LightDrift")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    EditButton()
                }
            }
            .sheet(isPresented: $showFinder) {
                BulbFinderView(model: model)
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

    private var statusSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(model.statusText)
                    .font(.headline)
                    .foregroundColor(model.isBulbReachable ? Color.primary : Color.orange)
                Text("Bulb address \(model.settings.bulbAddress)")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            .padding(.vertical, 4)
        }
    }

    private var powerSection: some View {
        Section {
            Button {
                model.togglePower()
            } label: {
                HStack(spacing: 14) {
                    Spacer()
                    Image(systemName: model.isRunning ? "power.circle.fill" : "power.circle")
                        .font(.system(size: 52))
                    Text(model.isRunning ? "On" : "Off")
                        .font(.title.bold())
                    Spacer()
                }
                .padding(.vertical, 8)
            }
            .disabled(model.settings.colors.isEmpty)

            if model.settings.colors.isEmpty {
                Text("Add at least one color before turning the bulb on.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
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
            Picker(
                "Style",
                selection: Binding(
                    get: { model.settings.style },
                    set: { model.settings.style = $0 }
                )
            ) {
                ForEach(ColorStyle.allCases) { style in
                    Text(style.label).tag(style)
                }
            }
            .pickerStyle(.segmented)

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
                    model.addColor(BulbColor(red: 255, green: 255, blue: 255))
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

    private var bulbSection: some View {
        Section {
            HStack {
                Text("Bulb address")
                Spacer()
                TextField(
                    "192.168.1.3",
                    text: Binding(
                        get: { model.settings.bulbAddress },
                        set: { model.settings.bulbAddress = $0 }
                    )
                )
                .multilineTextAlignment(.trailing)
                .keyboardType(.decimalPad)
                .frame(maxWidth: 160)
            }

            Button {
                model.findBulbs()
                showFinder = true
            } label: {
                Label("Find my bulb", systemImage: "wifi")
            }
        } header: {
            Text("Bulb")
        } footer: {
            Text("Your phone and the bulb must be on the same Wi-Fi.")
        }
    }

    private var logSection: some View {
        Section {
            HStack {
                Spacer()
                NavigationLink {
                    LogView()
                } label: {
                    Label("Log", systemImage: "doc.text")
                        .font(.footnote)
                }
                Spacer()
            }
        }
    }

    private var backgroundSection: some View {
        Section {
            Toggle(
                "Keep running in background",
                isOn: Binding(
                    get: { model.settings.keepRunningInBackground },
                    set: { model.settings.keepRunningInBackground = $0 }
                )
            )

            Button(role: .destructive) {
                model.turnOff(source: "Stop")
            } label: {
                Text("Stop")
            }
            .disabled(!model.isRunning)
        } header: {
            Text("Background")
        } footer: {
            Text("With this on, the colors keep changing after you lock the phone. Tap Stop to shut the bulb off.")
        }
    }
}
