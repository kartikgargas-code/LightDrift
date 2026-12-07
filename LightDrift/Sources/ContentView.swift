import SwiftUI
import UIKit

struct ContentView: View {
    @StateObject private var model = AppModel()
    @State private var tab: AppTab = .main

    // Kept as plain state so this screen does not rebuild on every live bulb update.
    @State private var accent: Color = .accentColor

    var body: some View {
        Group {
            switch tab {
            case .bulbs:
                BulbsTab(model: model)
            case .main:
                MainTab(model: model)
            case .settings:
                SettingsTab(model: model)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            TabBar(selection: $tab)
        }
        .environment(\.appAccent, accent)
        .tint(accent)
        .onAppear {
            accent = model.settings.accentColor.color
        }
        .onReceive(model.$settings.map { (settings: AppSettings) -> Color in settings.accentColor.color }.removeDuplicates()) { color in
            accent = color
        }
    }
}

enum AppTab: String, CaseIterable, Identifiable {
    case bulbs
    case main
    case settings

    var id: String { rawValue }

    var label: String {
        switch self {
        case .bulbs:
            return "Bulbs"
        case .main:
            return "Main"
        case .settings:
            return "Settings"
        }
    }

    var icon: String {
        switch self {
        case .bulbs:
            return "lightbulb.fill"
        case .main:
            return "slider.horizontal.3"
        case .settings:
            return "gearshape.fill"
        }
    }
}

struct TabBar: View {
    @Binding var selection: AppTab
    @Environment(\.appAccent) private var accent

    var body: some View {
        HStack(spacing: 6) {
            ForEach(AppTab.allCases) { item in
                tabButton(item)
            }
        }
        .padding(.horizontal, 10)
        .padding(.top, 8)
        .padding(.bottom, 4)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }

    private func tabButton(_ item: AppTab) -> some View {
        let selected = selection == item
        return Button {
            selection = item
        } label: {
            HStack(spacing: 7) {
                Image(systemName: item.icon)
                    .font(.system(size: selected ? 23 : 20, weight: selected ? .bold : .medium))
                Text(item.label)
                    .font(.system(size: selected ? 16 : 15, weight: selected ? .bold : .medium))
            }
            .foregroundColor(selected ? .white : .secondary)
            .padding(.horizontal, 8)
            .frame(maxWidth: .infinity, minHeight: 46)
            .background {
                if selected {
                    Capsule(style: .continuous).fill(accent)
                }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.label)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

/// A small clear row that gives every list enough room to scroll its last item clear of the fixed panel and tab bar.
struct ListBottomSpacer: View {
    var height: CGFloat = 28

    var body: some View {
        Color.clear
            .frame(height: height)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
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
                Section {
                    ListBottomSpacer()
                }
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
        Section {
            HStack {
                Button("All on") { model.allOn() }
                    .buttonStyle(.borderedProminent)
                Spacer()
                Button("All off", role: .destructive) { model.turnOff(source: "All off") }
                    .buttonStyle(.bordered)
            }
            .listRowSeparator(.hidden)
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
        } header: {
            HStack {
                Text("Bulbs")
                Spacer()
                Text("\(model.settings.bulbs.count) of 6")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        } footer: {
            Text("Your phone and the bulbs must be on the same Wi-Fi. Swipe a bulb to remove it. Add bulbs in Settings.")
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
                modeSection
                if model.settings.mode == .oneColor {
                    oneColorSection
                }
                if model.settings.mode == .scene {
                    styleSection
                    colorSection
                    sceneSection
                }
                Section {
                    ListBottomSpacer()
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Main")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    EditButton()
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                MainControlPanel(model: model)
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
                .font(.title3)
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
            ColorGrid(
                colors: model.settings.colors,
                maxCount: 12,
                binding: { model.colorBinding(for: $0) },
                onAdd: { model.addColor() },
                onDuplicate: { model.duplicateColor(id: $0) },
                onMoveLeft: { model.moveColor(id: $0, by: -1) },
                onMoveRight: { model.moveColor(id: $0, by: 1) },
                onDelete: { model.deleteColor(id: $0) }
            )
            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            .listRowSeparator(.hidden)
        } header: {
            HStack {
                Text("Colors")
                Spacer()
                Text("\(model.settings.colors.count) of 12")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        } footer: {
            Text("Tap a color to change it. Long press a color to duplicate, move or delete it. The bulb follows them in this order.")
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

/// The fixed strip that sits above the tab bar, so both wheels are always on screen and never inside the scrolling list.
struct MainControlPanel: View {
    @ObservedObject var model: AppModel

    var body: some View {
        VStack(spacing: 8) {
            HStack(spacing: 10) {
                Button {
                    model.turnOn()
                } label: {
                    Text("Start")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.borderedProminent)
                .disabled(model.settings.colors.isEmpty)

                Button {
                    model.stopMainScene()
                } label: {
                    Text("Stop")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 48)
                }
                .buttonStyle(.bordered)
                .disabled(!model.canStopScene)
            }

            ValueWheel(
                title: "Brightness",
                range: 1...100,
                unit: "%",
                value: model.settings.brightness,
                onChange: { model.settings.brightness = $0 }
            )

            ValueWheel(
                title: "Time for each color",
                range: 2...60,
                unit: " sec",
                value: model.settings.speed,
                onChange: { model.settings.speed = $0 }
            )
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 6)
        .background(.bar)
        .overlay(alignment: .top) { Divider() }
    }
}

// MARK: - Settings tab

struct SettingsTab: View {
    @ObservedObject var model: AppModel

    var body: some View {
        NavigationStack {
            List {
                bulbsSection
                accentSection
                backgroundSection
                logSection
                Section {
                    ListBottomSpacer()
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Settings")
        }
    }

    private var bulbsSection: some View {
        Section {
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
            Text("Bulbs")
        }
    }

    private var accentSection: some View {
        Section {
            AccentSquares(color: accentBinding)
                .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))

            ColorPicker("Custom color", selection: accentBinding, supportsOpacity: false)
        } header: {
            Text("Accent color")
        } footer: {
            Text("This color is used for the selected tab, the wheel markers, buttons and switches. The bulb power button keeps its own colors.")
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

    private var accentBinding: Binding<Color> {
        Binding(
            get: { model.settings.accentColor.color },
            set: { model.settings.accentColor.update(from: $0) }
        )
    }
}
