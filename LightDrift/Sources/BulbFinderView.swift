import SwiftUI

struct BulbFinderView: View {
    @ObservedObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                if model.isFindingBulbs {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Looking around your Wi-Fi…")
                    }
                }

                if model.foundBulbs.isEmpty {
                    Text(model.finderNote.isEmpty ? "No bulbs answered yet." : model.finderNote)
                        .foregroundColor(.secondary)
                }

                ForEach(model.foundBulbs, id: \.self) { address in
                    Button {
                        model.useBulb(at: address)
                        dismiss()
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "lightbulb.fill")
                                .foregroundColor(.yellow)
                            Text(address)
                                .foregroundColor(.primary)
                        }
                    }
                }
            }
            .navigationTitle("Find my bulb")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button("Close") {
                        dismiss()
                    }
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("Search again") {
                        model.findBulbs()
                    }
                    .disabled(model.isFindingBulbs)
                }
            }
        }
    }
}
