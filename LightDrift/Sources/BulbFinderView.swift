import SwiftUI
import UIKit

private struct FoundButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background(configuration.isPressed ? Color.accentColor.opacity(0.2) : Color.clear)
            .clipShape(RoundedRectangle(cornerRadius: ControlSize.buttonRadius))
    }
}

struct BulbFinderView: View {
    @ObservedObject var model: AppModel
    @State private var added = Set<String>()
    @State private var failed = Set<String>()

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
                        guard !added.contains(bulb.address) else { return }
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        if model.useFoundBulb(bulb, kind: model.finderKind) {
                            added.insert(bulb.address)
                            failed.remove(bulb.address)
                        } else {
                            failed.insert(bulb.address)
                        }
                    } label: {
                        foundRow(bulb)
                    }
                    .buttonStyle(FoundButtonStyle())
                    .disabled(added.contains(bulb.address))
                }
            } header: {
                Text("Found")
            }
        }
        .navigationTitle("Find my bulb")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Search again") {
                    added.removeAll()
                    failed.removeAll()
                    model.findBulbs()
                }
                .disabled(model.isFindingBulbs)
            }
        }
        .onAppear {
            model.findBulbs()
        }
        .onChange(of: model.finderKind) { _ in
            added.removeAll()
            failed.removeAll()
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

            if failed.contains(bulb.address) {
                Text("Could not add")
                    .font(.caption)
                    .foregroundColor(.red)
            } else {
                Label(added.contains(bulb.address) ? "Added" : "Add", systemImage: added.contains(bulb.address) ? "checkmark.circle.fill" : "plus.circle")
                    .frame(minWidth: 44, minHeight: 44)
            }
        }
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }

    private func macText(_ bulb: WiZFound) -> String {
        guard let mac = bulb.mac, !mac.isEmpty else { return "MAC unknown" }
        return "MAC \(mac)"
    }
}
