import SwiftUI
import Network

/// Experiment only. Open it from Settings by long-pressing the "Log" header.
/// Each button sends one UDP message to the saved WiZ bulb and writes the full raw reply to the Log.
struct WiZLabView: View {
    @ObservedObject var model: AppModel
    @StateObject private var probe = WiZProbe()

    private var bulb: BulbDevice? {
        model.settings.bulbs.first { $0.kind == .wiz }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ControlCard {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(bulb == nil ? "No saved WiZ bulb" : "Target: \(bulb?.name ?? "") at \(bulb?.address ?? "")")
                            .font(.subheadline.weight(.semibold))
                        Text("One UDP message per button, port 38899. Buttons 1 to 4 read only.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Text("Tests 7, 9 and 10 turn the bulb on white first, then send the test message.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                SettingsGroup(title: "Read") {
                    VStack(alignment: .leading, spacing: 10) {
                        button("1. getModelConfig", json: #"{"method":"getModelConfig","params":{}}"#)
                        button("2. getSystemConfig", json: #"{"method":"getSystemConfig","params":{}}"#)
                        button("3. getUserConfig", json: #"{"method":"getUserConfig","params":{}}"#)
                        button("4. getPilot", json: #"{"method":"getPilot","params":{}}"#)
                    }
                }

                SettingsGroup(title: "Write") {
                    VStack(alignment: .leading, spacing: 10) {
                        button("5. setPilot scene 256", json: #"{"method":"setPilot","params":{"state":true,"sceneId":256,"speed":100,"dimming":100}}"#)
                        button("6. setEffect red, green, blue", json: #"{"method":"setEffect","params":{"preview":{"state":1,"duration":6,"elm":[{"color":[255,0,0,0,0]},{"color":[0,255,0,0,0]},{"color":[0,0,255,0,0]}]}}}"#)
                        Text("Button 6 uses the setEffect preview sequence with 3 colors over 6 seconds, 2 seconds each.")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }

                experimentSection

                SettingsGroup(title: "Last reply") {
                    Text(probe.reply.isEmpty ? "No reply yet." : probe.reply)
                        .font(.system(.caption, design: .monospaced))
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .textSelection(.enabled)
                }
            }
            .padding(.horizontal, ControlSize.margin)
            .padding(.top, 8)
            .padding(.bottom, 100)
        }
        .navigationTitle("WiZ lab")
    }

    private var experimentSection: some View {
        SettingsGroup(title: "Experiment") {
            VStack(alignment: .leading, spacing: 10) {
                Button {
                    send(afterOn: true, "7. setEffect stepTime 2000", json: #"{"method":"setEffect","params":{"preview":{"state":1,"duration":6,"stepTime":[2000,2000,2000,2000],"elm":[{"color":[255,0,0,0,0]},{"color":[0,255,0,0,0]},{"color":[0,0,255,0,0]}]}}}"#)
                } label: {
                    Label("7. setEffect stepTime 2000", systemImage: "paperplane")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                Text("The document shows stepTime as a 4-number list and gives no unit. This test sends 2000 for each step, which should mean 1 second per step if it counts in milliseconds.")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Divider()

                Text("8. setEffect run or play: skipped. The document does not describe run or play fields for setEffect, so nothing was sent.")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Divider()

                Button {
                    send(afterOn: true, "9. setPilot scene 4", json: #"{"method":"setPilot","params":{"state":true,"sceneId":4,"speed":100,"dimming":100}}"#)
                } label: {
                    Label("9. setPilot scene 4", systemImage: "paperplane")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                Text("Scene 4 is Party. The bulb should change to a moving pattern.")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Divider()

                Button {
                    send(afterOn: true, "10. setPilot schdPsetId 1000", json: #"{"method":"setPilot","params":{"state":true,"schdPsetId":1000}}"#)
                } label: {
                    Label("10. setPilot schdPsetId 1000", systemImage: "paperplane")
                        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                }
                Text("The document lists schdPsetId as a scheduler preset number. It does not say what value is valid.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func send(afterOn: Bool, _ title: String, json: String) {
        guard let bulb = bulb else {
            Log.line("WiZ lab \(title): no saved WiZ bulb")
            return
        }
        if afterOn {
            probe.sendAfterOn(json, label: title, to: bulb.address)
        } else {
            probe.send(json, label: title, to: bulb.address)
        }
    }

    private func button(_ title: String, json: String) -> some View {
        Button {
            guard let bulb = bulb else {
                Log.line("WiZ lab \(title): no saved WiZ bulb")
                return
            }
            probe.send(json, label: title, to: bulb.address)
        } label: {
            Label(title, systemImage: "paperplane")
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        }
    }
}

/// One UDP round trip to the bulb. The request and the raw reply both go to the Log with a timestamp.
final class WiZProbe: ObservableObject {
    @Published private(set) var reply = ""

    /// Full white at full brightness, so the bulb is visibly on before every test.
    static let onMessage = #"{"method":"setPilot","params":{"state":true,"r":255,"g":255,"b":255,"dimming":100}}"#

    private var connection: NWConnection?

    /// Turns the bulb on first, then sends the test message.
    func sendAfterOn(_ json: String, label: String, to address: String) {
        send(Self.onMessage, label: "\(label) pre-on", to: address)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            self?.send(json, label: label, to: address)
        }
    }

    func send(_ json: String, label: String, to address: String) {
        let clean = address.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, let data = json.data(using: .utf8) else {
            Log.line("WiZ lab \(label): no target address")
            return
        }

        Log.line("WiZ lab \(label) request to \(clean):38899 \(json)")

        connection?.cancel()
        let conn = NWConnection(host: NWEndpoint.Host(clean), port: NWEndpoint.Port(rawValue: 38899)!, using: .udp)
        connection = conn
        var done = false

        conn.stateUpdateHandler = { state in
            switch state {
            case .ready:
                conn.send(content: data, completion: .contentProcessed { error in
                    if let error = error {
                        Log.line("WiZ lab \(label): send failed: \(error.localizedDescription)")
                        conn.cancel()
                    }
                })
                conn.receiveMessage { content, _, _, error in
                    guard !done else { return }
                    done = true
                    if let content = content, !content.isEmpty {
                        let text = String(data: content, encoding: .utf8) ?? "<\(content.count) bytes, not UTF-8>"
                        Log.line("WiZ lab \(label) reply: \(text)")
                        self.reply = text
                    } else {
                        Log.line("WiZ lab \(label): no reply (\(error.map { String(describing: $0) } ?? "empty"))")
                    }
                    conn.cancel()
                }
            case .failed(let error):
                guard !done else { return }
                done = true
                Log.line("WiZ lab \(label): connection failed: \(error.localizedDescription)")
                conn.cancel()
            case .waiting(let error):
                Log.line("WiZ lab \(label): connection waiting: \(error.localizedDescription)")
            default:
                break
            }
        }

        conn.start(queue: .main)

        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            guard !done else { return }
            done = true
            Log.line("WiZ lab \(label): no reply within 3 s")
            conn.cancel()
        }
    }
}
