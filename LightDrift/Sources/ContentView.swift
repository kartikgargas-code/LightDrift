import SwiftUI
import UIKit

enum ControlSize {
    static let cardRadius: CGFloat = 20
    static let cardPadding: CGFloat = 16
    static let square: CGFloat = 37
    static let squareRadius: CGFloat = 8
    static let squareSpacing: CGFloat = 6
    static let buttonHeight: CGFloat = 44
    static let buttonRadius: CGFloat = 12
    static let switchHeight: CGFloat = 54
    static let bulbDot: CGFloat = 21
    static let margin: CGFloat = 16
}

struct ContentView: View {
    @StateObject private var model = AppModel()
    @State private var tab: AppTab = .bulbs

    // Kept as plain state so this screen does not rebuild on every live bulb update.
    @State private var accent: Color = .accentColor
    @State private var textSize: TextSizeChoice = .medium

    // Measured once per layout so the app can log what the screen really has room for.
    @State private var screenHeight: CGFloat = 0
    @State private var contentHeight: CGFloat = 0
    @State private var tabBarHeight: CGFloat = 0
    @State private var safeBottom: CGFloat = 0
    @State private var loggedLayout = ""

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                contentArea
                TabBar(selection: $tab)
                    .background(HeightProbe { tabBarHeight = $0 })
            }
        }
        .environment(\.appAccent, accent)
        .environment(\.textScale, textSize.scale)
        .tint(accent)
        .dynamicTypeSize(textSize.dynamicType)
        .onAppear {
            accent = model.settings.accentColor.color
            textSize = model.settings.textSize
            readWindowMetrics()
            logLayout()
        }
        .onChange(of: layoutKey) { _, _ in logLayout() }
        .onReceive(model.$settings.map { (settings: AppSettings) -> Color in settings.accentColor.color }.removeDuplicates()) { color in
            accent = color
        }
        .onReceive(model.$settings.map { (settings: AppSettings) -> TextSizeChoice in settings.textSize }.removeDuplicates()) { size in
            textSize = size
        }
    }

    private var contentArea: some View {
        Group {
            switch tab {
            case .bulbs:
                BulbsTab(model: model)
            case .settings:
                SettingsTab(model: model)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(HeightProbe { contentHeight = $0 })
    }

    private var layoutKey: String {
        "\(Int(screenHeight))|\(Int(contentHeight))|\(Int(tabBarHeight))|\(Int(safeBottom))"
    }

    private func readWindowMetrics() {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        let window = scene?.windows.first { $0.isKeyWindow } ?? scene?.windows.first
        if let window = window {
            screenHeight = window.bounds.height
            safeBottom = window.safeAreaInsets.bottom
        } else if let screen = scene?.screen {
            screenHeight = screen.bounds.height
        }
    }

    private func logLayout() {
        if screenHeight <= 0 { readWindowMetrics() }
        guard screenHeight > 0, tabBarHeight > 0 else { return }
        let line = "layout: screen H=\(Int(screenHeight)), content H=\(Int(contentHeight)), tab bar H=\(Int(tabBarHeight)), safe bottom=\(Int(safeBottom))"
        guard line != loggedLayout else { return }
        loggedLayout = line
        Log.line(line)
    }
}

/// Reports the height of whatever it is attached to, so the layout line reflects the real screen.
struct HeightProbe: View {
    let onChange: (CGFloat) -> Void

    var body: some View {
        GeometryReader { geo in
            Color.clear
                .onAppear { onChange(geo.size.height) }
                .onChange(of: geo.size.height) { _, newHeight in onChange(newHeight) }
        }
        .allowsHitTesting(false)
    }
}

enum AppTab: String, CaseIterable, Identifiable {
    case bulbs
    case settings

    var id: String { rawValue }

    var label: String {
        switch self {
        case .bulbs:
            return "Bulbs"
        case .settings:
            return "Settings"
        }
    }

    var icon: String {
        switch self {
        case .bulbs:
            return "lightbulb.fill"
        case .settings:
            return "gearshape.fill"
        }
    }
}

struct TabBar: View {
    @Binding var selection: AppTab
    @Environment(\.appAccent) private var accent
    @Environment(\.textScale) private var textScale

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
    }

    private func tabButton(_ item: AppTab) -> some View {
        let selected = selection == item
        return Button {
            selection = item
        } label: {
            HStack(spacing: 7) {
                Image(systemName: item.icon)
                    .font(.system(size: (selected ? 23 : 20) * textScale, weight: selected ? .bold : .medium))
                Text(item.label)
                    .font(.system(size: (selected ? 16 : 15) * textScale, weight: selected ? .bold : .medium))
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

/// A rounded card that stands in for a grouped list section inside a LazyVStack.
struct SectionCard<Content: View>: View {
    let title: String?
    private let content: Content

    init(title: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title = title {
                Text(title)
                    .font(.footnote.weight(.semibold))
                    .foregroundColor(.secondary)
            }
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(Color(UIColor.secondarySystemGroupedBackground))
        )
    }
}

/// The compact card used by the Bulbs and Settings screens.
struct ControlCard<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(ControlSize.cardPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: ControlSize.cardRadius, style: .continuous)
                    .fill(Color(UIColor.secondarySystemGroupedBackground))
            )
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
        VStack(spacing: 0) {
            GeometryReader { geometry in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        subtitle
                        bulbSection(cardHeight: heightForCards(in: geometry.size.height))
                    }
                    .padding(.horizontal, ControlSize.margin)
                    .padding(.top, 8)
                    .padding(.bottom, 16)
                }
            }
            quickActions
                .padding(.horizontal, ControlSize.margin)
                .padding(.vertical, 8)
                .background(.bar)
        }
        .navigationTitle("Bulbs")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    MainControlsView(model: model)
                } label: {
                    Text("Main")
                }
            }
        }
    }

    private func heightForCards(in availableHeight: CGFloat) -> CGFloat {
        let count = max(model.settings.bulbs.count, 1)
        let room = availableHeight - 46 - CGFloat(count) * 12
        return max(188, room / CGFloat(count))
    }

    private var subtitle: some View {
        Text("\(model.settings.bulbs.count) \(model.settings.bulbs.count == 1 ? "light" : "lights") at home")
            .font(.subheadline)
            .foregroundColor(.secondary)
            .padding(.leading, 4)
    }

    private var quickActions: some View {
        ControlCard {
            VStack(alignment: .leading, spacing: 10) {
                Text("Quick actions")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(.secondary)
                HStack(spacing: 10) {
                    Button("Turn all on") { model.allOn() }
                        .buttonStyle(.borderedProminent)
                        .frame(maxWidth: .infinity)
                    Button("Turn all off", role: .destructive) { model.turnOff(source: "All off") }
                        .buttonStyle(.bordered)
                        .tint(.offPower)
                        .frame(maxWidth: .infinity)
                }
            }
        }
    }

    private func bulbSection(cardHeight: CGFloat) -> some View {
        Group {
            if model.settings.bulbs.isEmpty {
                ControlCard {
                    Text("No bulbs yet. Add one in Settings.")
                        .foregroundColor(.secondary)
                }
            }

            ForEach(Array(model.settings.bulbs.enumerated()), id: \.element.id) { index, bulb in
                BulbRow(model: model, live: model.live, bulb: bulb, cardHeight: cardHeight)
                    .contextMenu {
                        Button(role: .destructive) {
                            model.deleteBulbs(at: IndexSet(integer: index))
                        } label: {
                            Label("Delete", systemImage: "trash")
                        }
                    }
            }
        }
    }
}

// MARK: - Main controls

/// Both editors reserve real space for the fixed controls below their scrolling cards.
struct SceneControlLayout<Cards: View, Panel: View>: View {
    let cards: Cards
    let panel: (CGFloat) -> Panel

    init(@ViewBuilder cards: () -> Cards, @ViewBuilder panel: @escaping (CGFloat) -> Panel) {
        self.cards = cards()
        self.panel = panel
    }

    var body: some View {
        GeometryReader { geometry in
            VStack(spacing: 0) {
                ScrollView {
                    cards
                        .padding(.horizontal, ControlSize.margin)
                        .padding(.top, 8)
                        .padding(.bottom, 36)
                }
                panel(min(260, max(185, geometry.size.height * 0.34)))
            }
        }
    }
}

struct MainControlsView: View {
    @ObservedObject var model: AppModel
    @State private var showSceneNamePrompt = false
    @State private var newSceneName = ""

    var body: some View {
        SceneControlLayout {
                LazyVStack(alignment: .leading, spacing: 12) {
                    modeSection
                    if model.settings.mode == .oneColor {
                        oneColorSection
                    }
                    if model.settings.mode == .scene {
                        styleSection
                        colorSection
                        sceneSection
                    }
                }
        } panel: { sliderHeight in
            MainControlPanel(model: model, sliderHeight: sliderHeight) {
                newSceneName = ""
                showSceneNamePrompt = true
            }
        }
        .navigationTitle("Main")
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

    private var modeSection: some View {
        SettingsGroup(title: "Mode") {
            ModeSelector(mode: Binding(
                get: { model.settings.mode },
                set: { model.setMode($0) }
            ))
        }
    }

    private var oneColorSection: some View {
        SettingsGroup(title: "One color") {
            ColorPicker("Color", selection: model.mainColorBinding, supportsOpacity: false)
                .font(.title3)
        }
    }

    private var styleSection: some View {
        SettingsGroup(title: "Style") {
            StyleSelector(style: Binding(
                get: { model.settings.style },
                set: { model.settings.style = $0 }
            ))
        }
    }

    private var colorSection: some View {
        SettingsGroup(title: "Colors · \(model.settings.colors.count) of 12") {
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
        }
    }

    private var sceneSection: some View {
        SettingsGroup(title: "Scenes · \(model.settings.scenes.count) of 10") {
            if model.settings.scenes.isEmpty {
                Text("No saved scenes yet.")
                    .foregroundColor(.secondary)
            }

            ForEach(Array(model.settings.scenes.enumerated()), id: \.element.id) { index, scene in
                VStack(spacing: 0) {
                    if index > 0 {
                        Divider().padding(.vertical, 4)
                    }
                    SceneRow(model: model, scene: scene)
                        .contextMenu {
                            Button(role: .destructive) {
                                model.deleteScenes(at: IndexSet(integer: index))
                            } label: {
                                Label("Delete", systemImage: "trash")
                            }
                        }
                }
            }

        }
    }
}

/// Fixed controls below Main's scrolling colors and scenes.
struct MainControlPanel: View {
    @ObservedObject var model: AppModel
    let sliderHeight: CGFloat
    let onSaveScene: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            powerRow
            valueControls
            if model.settings.mode == .scene {
                Button(action: onSaveScene) {
                    Label("Save Scene", systemImage: "square.and.arrow.down")
                        .frame(maxWidth: .infinity, minHeight: ControlSize.buttonHeight)
                }
                .buttonStyle(.bordered)
                .disabled(model.settings.scenes.count >= 10)
            }
        }
        .padding(.horizontal, ControlSize.margin)
        .padding(.top, 6)
        .padding(.bottom, 6)
        .background(.bar)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var valueControls: some View {
        HStack(spacing: 10) {
            VerticalValueWheel(title: "Brightness", range: 1...100, unit: "%", value: model.settings.brightness) {
                model.settings.brightness = $0
                model.flushPendingFlows()
            }
            .frame(height: sliderHeight)
            VerticalValueWheel(title: "Time for each color", range: 2...60, unit: " sec", value: model.settings.speed) {
                model.settings.speed = $0
                model.flushPendingFlows()
            }
            .frame(height: sliderHeight)
        }
    }

    private var powerRow: some View {
        HStack(spacing: 10) {
            Button {
                model.turnOn()
            } label: {
                Text("Start")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: ControlSize.buttonHeight)
            }
            .buttonStyle(.borderedProminent)
            .disabled(model.settings.colors.isEmpty)

            Button {
                model.stopMainScene()
            } label: {
                Text("Stop")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: ControlSize.buttonHeight)
            }
            .buttonStyle(.bordered)
            .tint(.offPower)
            .disabled(!model.canStopScene)
        }
        .frame(height: ControlSize.buttonHeight)
    }
}

// MARK: - Settings tab

struct SettingsTab: View {
    @ObservedObject var model: AppModel

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                bulbsSection
                lookSection
                backgroundSection
                logSection
                Text(BuildInfo.label)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
            }
            .padding(.horizontal, ControlSize.margin)
            .padding(.top, 8)
            .padding(.bottom, 100)
        }
        .navigationTitle("Settings")
    }

    private var bulbsSection: some View {
        SettingsGroup(title: "Bulbs") {
            VStack(alignment: .leading, spacing: 12) {
                if model.settings.bulbs.count < 6 {
                    NavigationLink {
                        AddBulbView(model: model)
                    } label: {
                        Label("Add bulb", systemImage: "plus.circle")
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                    }
                }
                if model.settings.bulbs.count < 6 { Divider() }
                NavigationLink {
                    BulbFinderView(model: model)
                } label: {
                    Label("Find my bulb", systemImage: "wifi")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
            }
        }
    }

    private var lookSection: some View {
        SettingsGroup(title: "Look") {
            VStack(alignment: .leading, spacing: 14) {
                Text("Accent color")
                    .font(.subheadline.weight(.semibold))
                AccentSquares(color: accentBinding)
                ColorPicker("Custom color", selection: accentBinding, supportsOpacity: false)
                Divider()
                Picker("Text size", selection: Binding(
                    get: { model.settings.textSize },
                    set: { model.settings.textSize = $0 }
                )) {
                    ForEach(TextSizeChoice.allCases) { choice in
                        Text(choice.label).tag(choice)
                    }
                }
            }
        }
    }

    private var backgroundSection: some View {
        SettingsGroup(title: "Background") {
            VStack(alignment: .leading, spacing: 14) {
                Toggle(
                    "Resume last scene",
                    isOn: Binding(
                        get: { model.settings.resumeLastScene },
                        set: { model.settings.resumeLastScene = $0 }
                    )
                )
                Divider()
                Toggle(
                    "Keep running in background",
                    isOn: Binding(
                        get: { model.settings.keepRunningInBackground },
                        set: { model.settings.keepRunningInBackground = $0 }
                    )
                )
            }
        }
    }

    private var logSection: some View {
        SettingsGroup(title: "Log") {
            NavigationLink {
                LogView()
            } label: {
                Label("Open Log", systemImage: "doc.text")
                    .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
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

struct SettingsGroup<Content: View>: View {
    let title: String
    private let content: Content

    init(title: String, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.caption.weight(.semibold))
                .foregroundColor(.secondary)
                .padding(.leading, 4)
            ControlCard { content }
        }
    }
}
