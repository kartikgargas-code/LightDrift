import SwiftUI

struct BulbRow: View {
    @ObservedObject var model: AppModel
    let bulb: BulbDevice

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading
            powerControl
            followPicker
            if !bulb.followsMain { ownColorsLink }
        }
        .padding(.vertical, 4)
    }

    private var heading: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                Text(bulb.name).font(.headline)
                Text(bulb.kind.label)
                    .font(.caption2)
                    .foregroundColor(.secondary)
            }
            Text(bulb.address)
                .font(.caption)
                .foregroundColor(.secondary)
        }
    }

    private var powerControl: some View {
        HStack(spacing: 12) {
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
            .accessibilityLabel("Turn \(bulb.name) \(nextPower ? "on" : "off")")
            Text(powerLabel)
                .foregroundColor(powerColor)
        }
    }

    private var nextPower: Bool {
        !(model.session(for: bulb.id)?.displayedPower ?? !bulb.isHeldOff)
    }

    private var powerColor: Color {
        guard let on = model.session(for: bulb.id)?.displayedPower else { return .gray }
        return on ? .green : .orange
    }

    private var powerLabel: String {
        guard let on = model.session(for: bulb.id)?.displayedPower else { return "Not answering" }
        return on ? "On" : "Off"
    }

    private var followPicker: some View {
        Picker("Follows", selection: Binding(
            get: { bulb.followsMain },
            set: { model.setFollowsMain(bulb.id, $0) }
        )) {
            Text("Main control").tag(true)
            Text("Own colors").tag(false)
        }
        .pickerStyle(.menu)
    }

    private var ownColorsLink: some View {
        NavigationLink {
            BulbOwnColorsView(model: model, id: bulb.id)
        } label: {
            Label("Own colors (\(bulb.ownColors.count))", systemImage: "paintpalette")
        }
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
            } else {
                Text("Bulb removed")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle(bulb?.name ?? "Own colors")
        .toolbar { EditButton() }
    }

    private func colorSection(_ bulb: BulbDevice) -> some View {
        Section("Colors (\(bulb.ownColors.count) of 12)") {
            ForEach(bulb.ownColors) { color in
                ColorRow(binding: model.ownColorBinding(for: id, colorID: color.id))
            }
            .onDelete { model.deleteOwnColors(for: id, at: $0) }
            .onMove { model.moveOwnColors(for: id, from: $0, to: $1) }
            if bulb.ownColors.count < 12 {
                Button {
                    model.addOwnColor(for: id)
                } label: {
                    Label("Add a color", systemImage: "plus.circle")
                }
            }
        }
    }

    private func styleSection(_ bulb: BulbDevice) -> some View {
        Section("Style") {
            Picker("Style", selection: model.ownStyleBinding(for: id)) {
                ForEach(ColorStyle.allCases) { style in Text(style.label).tag(style) }
            }
            .pickerStyle(.segmented)
            Text(bulb.ownStyle.detail)
                .font(.footnote)
                .foregroundColor(.secondary)
        }
    }

    private func speedSection(_ bulb: BulbDevice) -> some View {
        Section("Speed") {
            HStack {
                Text("Time for each color")
                Spacer()
                Text("\(Int(bulb.ownSpeed)) sec").foregroundColor(.secondary)
            }
            Slider(value: model.ownSpeedBinding(for: id), in: 2...60, step: 1)
        }
    }

    private func brightnessSection(_ bulb: BulbDevice) -> some View {
        Section("Brightness") {
            HStack {
                Text("How bright")
                Spacer()
                Text("\(Int(bulb.ownBrightness))%").foregroundColor(.secondary)
            }
            Slider(value: model.ownBrightnessBinding(for: id), in: 10...100, step: 1)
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
            } footer: {
                Text("Give the bulb a name you recognise. The address is the number your Wi-Fi gave it.")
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
