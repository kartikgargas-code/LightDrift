import SwiftUI

struct BulbRow: View {
    @ObservedObject var model: AppModel
    let bulb: BulbDevice

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            heading
            powerButtons
            followPicker
            if !bulb.followsMain { ownColorControls }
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
            Text("\(bulb.address) · \(bulb.isHeldOff ? "Off" : statusText)")
                .font(.caption)
                .foregroundColor(bulb.isHeldOff ? .orange : .secondary)
        }
    }

    private var powerButtons: some View {
        HStack {
            Button("On") { model.setBulbPower(bulb.id, on: true) }
                .buttonStyle(.bordered)
            Button("Off") { model.setBulbPower(bulb.id, on: false) }
                .buttonStyle(.bordered)
        }
    }

    private var followPicker: some View {
        Picker("Follows", selection: Binding(
            get: { bulb.followsMain },
            set: { model.setFollowsMain(bulb.id, $0) }
        )) {
            Text("Main control").tag(true)
            Text("Own color").tag(false)
        }
        .pickerStyle(.menu)
    }

    private var ownColorControls: some View {
        VStack(alignment: .leading, spacing: 6) {
            ColorPicker("Own color", selection: model.ownColorBinding(for: bulb.id), supportsOpacity: false)
            HStack {
                Text("Brightness")
                Spacer()
                Text("\(Int(bulb.ownBrightness))%")
                    .foregroundColor(.secondary)
            }
            Slider(value: model.ownBrightnessBinding(for: bulb.id), in: 10...100, step: 1)
        }
    }

    private var statusText: String {
        model.session(for: bulb.id)?.statusText ?? "Not checked yet"
    }
}

struct AddBulbView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    @State private var kind: BulbKind = .yeelight
    @State private var name = ""
    @State private var address = BulbKind.yeelight.defaultAddress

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
                    model.addBulb(
                        name: trimmedName.isEmpty ? "\(kind.label) bulb" : trimmedName,
                        address: address,
                        kind: kind
                    )
                    dismiss()
                } label: {
                    Label("Add bulb", systemImage: "plus.circle")
                }
                .disabled(address.trimmingCharacters(in: .whitespaces).isEmpty || model.settings.bulbs.count >= 6)
            }
        }
        .navigationTitle("Add bulb")
    }
}
