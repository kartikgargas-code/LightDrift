import SwiftUI

extension Color {
    static let offPower = Color(red: 174.0 / 255.0, green: 45.0 / 255.0, blue: 45.0 / 255.0)
}

struct BulbRow: View {
    @ObservedObject var model: AppModel
    @ObservedObject var live: BulbLiveStatus
    let bulb: BulbDevice
    let cardHeight: CGFloat

    var body: some View {
        ControlCard {
            VStack(alignment: .leading, spacing: 0) {
                heading
                Spacer(minLength: 8)
                followsSwitch
                Spacer(minLength: 8)
                colorRow
            }
            .frame(height: max(0, cardHeight - 32))
        }
    }

    private var heading: some View {
        HStack(spacing: 12) {
            Text(bulb.name)
                .font(.headline)
            Spacer()
            BulbPowerButton(model: model, live: live, bulb: bulb)
        }
    }

    private var followsSwitch: some View {
        FollowsControl(followsMain: Binding(
            get: { bulb.followsMain },
            set: { model.setFollowsMain(bulb.id, $0) }
        ))
    }

    private var colorRow: some View {
        NavigationLink {
            if bulb.followsMain {
                MainControlsView(model: model)
            } else {
                BulbOwnColorsView(model: model, id: bulb.id)
            }
        } label: {
            HStack(spacing: 10) {
                colorPreview
                Spacer(minLength: 0)
                Image(systemName: "chevron.right")
                    .font(.body.weight(.semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 36, height: 44)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(bulb.followsMain ? "Open Main" : "Edit My colors")
    }

    private var colorPreview: some View {
        GeometryReader { geometry in
            let count = max(activeColors.count, 1)
            let dot = min(ControlSize.bulbDot, max(4, (geometry.size.width - CGFloat(count - 1) * 4) / CGFloat(count)))
            HStack(spacing: 4) {
                ForEach(activeColors) { color in
                    Circle()
                        .fill(color.color)
                        .frame(width: dot, height: dot)
                }
            }
        }
        .frame(height: ControlSize.bulbDot)
        .accessibilityHidden(true)
    }

    private var activeColors: [BulbColor] {
        if !bulb.followsMain { return bulb.ownColors }
        return model.settings.mode == .oneColor ? [model.settings.mainColor] : model.settings.colors
    }

}

/// The bulb's power button keeps the existing on/off behavior inside the compact card.
struct BulbPowerButton: View {
    @ObservedObject var model: AppModel
    @ObservedObject var live: BulbLiveStatus
    let bulb: BulbDevice

    var body: some View {
        Button {
            model.setBulbPower(bulb.id, on: nextPower)
        } label: {
            Image(systemName: "power")
                .font(.title3.bold())
                .foregroundColor(.white)
                .frame(width: 46, height: 46)
                .background(Circle().fill(powerColor))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(powerAccessibility)
    }

    private var nextPower: Bool {
        !(model.session(for: bulb.id)?.displayedPower ?? !bulb.isHeldOff)
    }

    private var powerColor: Color {
        guard let on = model.session(for: bulb.id)?.displayedPower else { return .gray }
        return on ? .green : .offPower
    }

    private var powerAccessibility: String {
        guard let on = model.session(for: bulb.id)?.displayedPower else {
            return "\(bulb.name) is not answering"
        }
        return "\(bulb.name) is \(on ? "on" : "off")"
    }
}

struct BulbOwnColorsView: View {
    @ObservedObject var model: AppModel
    let id: UUID

    private var bulb: BulbDevice? { model.settings.bulbs.first { $0.id == id } }

    var body: some View {
        SceneControlLayout {
                if let bulb = bulb {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        styleSection(bulb)
                        colorSection(bulb)
                    }
                } else {
                    Text("Bulb removed")
                }
        } panel: { sliderHeight in
            if let bulb = bulb {
                MyControlPanel(model: model, id: id, bulb: bulb, sliderHeight: sliderHeight)
            }
        }
        .navigationTitle(bulb?.name ?? "My colors")
    }

    private func colorSection(_ bulb: BulbDevice) -> some View {
        SettingsGroup(title: "Colors · \(bulb.ownColors.count) of 12") {
            ColorGrid(
                colors: bulb.ownColors,
                maxCount: 12,
                binding: { model.ownColorBinding(for: id, colorID: $0) },
                onAdd: { model.addOwnColor(for: id) },
                onDuplicate: { model.duplicateOwnColor(for: id, colorID: $0) },
                onMoveLeft: { model.moveOwnColor(for: id, colorID: $0, by: -1) },
                onMoveRight: { model.moveOwnColor(for: id, colorID: $0, by: 1) },
                onDelete: { model.deleteOwnColor(for: id, colorID: $0) }
            )
        }
    }

    private func styleSection(_ bulb: BulbDevice) -> some View {
        SettingsGroup(title: "Style") {
            StyleSelector(style: model.ownStyleBinding(for: id))
        }
    }
}

struct MyControlPanel: View {
    @ObservedObject var model: AppModel
    let id: UUID
    let bulb: BulbDevice
    let sliderHeight: CGFloat

    var body: some View {
        HStack(spacing: 10) {
            VerticalValueWheel(title: "Brightness", range: 1...100, unit: "%", value: bulb.ownBrightness) { newValue in
                var brightness = model.ownBrightnessBinding(for: id)
                brightness.wrappedValue = newValue
                model.flushPendingFlows()
            }
            .frame(height: sliderHeight)
            VerticalValueWheel(title: "Time for each color", range: 2...60, unit: " sec", value: bulb.ownSpeed) { newValue in
                var speed = model.ownSpeedBinding(for: id)
                speed.wrappedValue = newValue
                model.flushPendingFlows()
            }
            .frame(height: sliderHeight)
        }
        .padding(.horizontal, ControlSize.margin)
        .padding(.vertical, 8)
        .background(.bar)
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct AddBulbView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var kind: BulbKind = .yeelight
    @State private var name = ""
    @State private var address = BulbKind.yeelight.defaultAddress
    @State private var problem = ""
    @State private var showProblem = false

    var body: some View {
        Form {
            Section {
                Picker("Type", selection: $kind) {
                    ForEach(BulbKind.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.segmented)
                .onChange(of: kind) { newKind in
                    if address.isEmpty || address == BulbKind.wiz.defaultAddress || address == BulbKind.yeelight.defaultAddress {
                        address = newKind.defaultAddress
                    }
                }

                TextField("Name", text: $name)
                TextField("Address", text: $address)
                    .keyboardType(.decimalPad)
            } header: {
                Text("New bulb")
            }

            Section {
                Button {
                    let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let message = model.addBulb(
                        name: trimmedName.isEmpty ? "\(kind.label) bulb" : trimmedName,
                        address: address,
                        kind: kind
                    ) {
                        problem = message
                        showProblem = true
                    } else {
                        dismiss()
                    }
                } label: {
                    Label("Add bulb", systemImage: "plus.circle")
                }
                .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || model.settings.bulbs.count >= 6)
            }
        }
        .navigationTitle("Add bulb")
        .alert("Cannot add this bulb", isPresented: $showProblem) {
            Button("OK", role: .cancel) { }
        } message: {
            Text(problem)
        }
    }
}
