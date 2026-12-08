import SwiftUI

struct BulbRow: View {
    @ObservedObject var model: AppModel
    @ObservedObject var live: BulbLiveStatus
    let bulb: BulbDevice
    let showMain: () -> Void
    @State private var openMine = false

    var body: some View {
        ControlCard {
            VStack(alignment: .leading, spacing: 14) {
                heading
                Divider()
                colorRow
            }
        }
        .background(
            NavigationLink(isActive: $openMine) {
                BulbOwnColorsView(model: model, id: bulb.id)
            } label: {
                EmptyView()
            }
            .hidden()
        )
    }

    private var heading: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 5) {
                Text(bulb.name)
                    .font(.headline)
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor)
                        .frame(width: 8, height: 8)
                    Text(statusLabel)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }
            Spacer()
            BulbPowerButton(model: model, live: live, bulb: bulb)
        }
    }

    private var colorRow: some View {
        HStack(spacing: 10) {
            FollowsControl(followsMain: Binding(
                get: { bulb.followsMain },
                set: { model.setFollowsMain(bulb.id, $0) }
            ))
            colorPreview
            Spacer(minLength: 0)
            Button {
                if bulb.followsMain { showMain() } else { openMine = true }
            } label: {
                Image(systemName: "chevron.right")
                    .font(.body.weight(.semibold))
                    .foregroundColor(.secondary)
                    .frame(width: 36, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(bulb.followsMain ? "Open Main" : "Edit My colors")
        }
    }

    private var colorPreview: some View {
        HStack(spacing: 4) {
            ForEach(Array(activeColors.prefix(3))) { color in
                Circle()
                    .fill(color.color)
                    .frame(width: 14, height: 14)
            }
            if activeColors.count > 3 {
                Text("+\(activeColors.count - 3)")
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
        }
        .accessibilityHidden(true)
    }

    private var activeColors: [BulbColor] {
        if !bulb.followsMain { return bulb.ownColors }
        return model.settings.mode == .oneColor ? [model.settings.mainColor] : model.settings.colors
    }

    private var statusLabel: String {
        guard let on = model.session(for: bulb.id)?.displayedPower else { return "Not answering" }
        return on ? "On" : "Off"
    }

    private var statusColor: Color {
        guard let on = model.session(for: bulb.id)?.displayedPower else { return .gray }
        return on ? .green : .orange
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
        return on ? .green : .orange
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
        List {
            if let bulb = bulb {
                colorSection(bulb)
                styleSection(bulb)
                speedSection(bulb)
                brightnessSection(bulb)
                Section {
                    ListBottomSpacer()
                }
            } else {
                Text("Bulb removed")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(bulb?.name ?? "My colors")
    }

    private func colorSection(_ bulb: BulbDevice) -> some View {
        Section {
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
            .listRowInsets(EdgeInsets(top: 12, leading: 16, bottom: 12, trailing: 16))
            .listRowSeparator(.hidden)
        } header: {
            Text("Colors (\(bulb.ownColors.count) of 12)")
        }
    }

    private func styleSection(_ bulb: BulbDevice) -> some View {
        Section("Style") {
            StyleSelector(style: model.ownStyleBinding(for: id))
        }
    }

    private func speedSection(_ bulb: BulbDevice) -> some View {
        Section("Time for each color") {
            ValueWheel(
                title: "Seconds",
                range: 2...60,
                unit: " sec",
                value: bulb.ownSpeed,
                onChange: { newValue in
                    var speed = model.ownSpeedBinding(for: id)
                    speed.wrappedValue = newValue
                    model.flushPendingFlows()
                }
            )
        }
    }

    private func brightnessSection(_ bulb: BulbDevice) -> some View {
        Section("Brightness") {
            ValueWheel(
                title: "Percent",
                range: 1...100,
                unit: "%",
                value: bulb.ownBrightness,
                onChange: { newValue in
                    var brightness = model.ownBrightnessBinding(for: id)
                    brightness.wrappedValue = newValue
                    model.flushPendingFlows()
                }
            )
        }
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
