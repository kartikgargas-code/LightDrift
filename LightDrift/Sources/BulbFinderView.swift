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
            } footer: {
                Text(model.finderKind == .wiz
                     ? "WiZ bulbs are found by asking every address on your Wi-Fi."
                     : "Yeelight bulbs are found by knocking on port 55443 of every address.")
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

                ForEach(model.foundBulbs, id: \.self) { address in
                    Button {
                        model.useFoundBulb(address: address, kind: model.finderKind)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "lightbulb.fill")
                                .foregroundColor(.yellow)
                            Text(address)
                                .foregroundColor(.primary)
                        }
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
}
