import SwiftUI

struct BulbFinderView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        List {
            Section {
                Picker("Type", selection: $model.finderKind) {
                    ForEach(BulbKind.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.segmented)
            }

            Section {
                if model.isFindingBulbs {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Looking around your Wi-Fi…")
                    }
                }

                if model.foundBulbs.isEmpty {
                    Text(model.finderNote.isEmpty ? "No bulbs found yet." : model.finderNote)
                        .foregroundColor(.secondary)
                }

                ForEach(model.foundBulbs) { bulb in
                    Button {
                        model.useFoundBulb(bulb, kind: model.finderKind)
                    } label: {
                        foundRow(bulb)
                    }
                }
            } header: {
                Text("Found")
            }
        }
        .navigationTitle("Find my bulb")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Search again") {
                    model.findBulbs()
                }
                .disabled(model.isFindingBulbs)
            }
        }
        .onAppear {
            model.findBulbs()
        }
        .onChange(of: model.finderKind) { _ in
            model.findBulbs()
        }
    }

    private func foundRow(_ bulb: WiZFound) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "lightbulb.fill")
                .foregroundColor(.yellow)

            VStack(alignment: .leading, spacing: 2) {
                Text(bulb.address)
                    .foregroundColor(.primary)
                Text(macText(bulb))
                    .font(.caption)
                    .foregroundColor(.secondary)
            }

            Spacer()

            Image(systemName: "plus.circle")
                .foregroundColor(.accentColor)
        }
    }

    private func macText(_ bulb: WiZFound) -> String {
        guard let mac = bulb.mac, !mac.isEmpty else { return "MAC unknown" }
        return "MAC \(mac)"
    }
}
