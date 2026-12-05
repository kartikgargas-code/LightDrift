import SwiftUI
import UIKit

struct LogView: View {
    @ObservedObject private var store = LogStore.shared

    var body: some View {
        List {
            if store.lines.isEmpty {
                Text("No log lines yet.")
                    .foregroundColor(.secondary)
            } else {
                ForEach(store.lines) { entry in
                    Text(entry.text)
                        .font(.system(.caption, design: .monospaced))
                }
            }
        }
        .navigationTitle("Log")
        .toolbar {
            ToolbarItem(placement: .navigationBarTrailing) {
                Button("Copy") {
                    UIPasteboard.general.string = store.text
                }
                .disabled(store.lines.isEmpty)
            }
        }
    }
}
