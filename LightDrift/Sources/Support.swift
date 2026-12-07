import Combine
import Foundation
import os

struct LogEntry: Identifiable {
    let id = UUID()
    let text: String
}

final class LogStore: ObservableObject {
    static let shared = LogStore()
    @Published private(set) var lines: [LogEntry] = []

    private let formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss.SSS"
        return formatter
    }()
    private let lock = NSLock()

    private init() {}

    func add(_ message: String) {
        lock.lock()
        let stamp = formatter.string(from: Date())
        lock.unlock()
        let entry = LogEntry(text: "\(stamp)  \(message)")
        DispatchQueue.main.async {
            self.lines.append(entry)
            if self.lines.count > 500 {
                self.lines.removeFirst(self.lines.count - 500)
            }
        }
    }

    var text: String {
        lines.map(\.text).joined(separator: "\n")
    }
}

enum Log {
    private static let logger = Logger(subsystem: "com.lightdrift.app", category: "LightDrift")

    static func line(_ message: String) {
        logger.log("\(message, privacy: .public)")
        print("LightDrift: \(message)")
        LogStore.shared.add(message)
    }
}

enum BuildInfo {
    static var label: String {
        let bundle = Bundle.main
        let build = (bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String) ?? ""
        let stamp = (bundle.object(forInfoDictionaryKey: "LightDriftBuildStamp") as? String) ?? ""
        let shortStamp = String(stamp.prefix(7))

        if build.isEmpty && shortStamp.isEmpty {
            return "Build unknown"
        }
        if shortStamp.isEmpty {
            return "Build \(build)"
        }
        if build.isEmpty {
            return "Build \(shortStamp)"
        }
        return "Build \(build) (\(shortStamp))"
    }
}

enum SettingsStore {
    private static let key = "lightdrift.settings.v1"

    static func load() -> AppSettings {
        guard let data = UserDefaults.standard.data(forKey: key),
              let stored = try? JSONDecoder().decode(AppSettings.self, from: data) else {
            return AppSettings.standard
        }
        return stored
    }

    static func save(_ settings: AppSettings) {
        guard let data = try? JSONEncoder().encode(settings) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

enum NetworkInfo {
    static func wifiIPv4() -> String? {
        var address: String?
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var pointer: UnsafeMutablePointer<ifaddrs>? = first
        while let current = pointer {
            let entry = current.pointee
            let name = String(cString: entry.ifa_name)
            guard let addr = entry.ifa_addr else {
                pointer = entry.ifa_next
                continue
            }
            if addr.pointee.sa_family == UInt8(AF_INET) && name.hasPrefix("en") {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                let result = getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST)
                if result == 0 {
                    let ip = String(cString: host)
                    if !ip.hasPrefix("127.") {
                        address = ip
                        break
                    }
                }
            }
            pointer = entry.ifa_next
        }
        return address
    }

    static func subnetPrefix() -> String? {
        guard let ip = wifiIPv4() else { return nil }
        let parts = ip.split(separator: ".")
        guard parts.count == 4 else { return nil }
        return parts[0...2].joined(separator: ".")
    }
}

enum BulbCommand {
    static func getPilot() -> Data {
        wrap([
            "method": "getPilot",
            "params": [String: Any]()
        ])
    }

    static func setPilot(red: Int, green: Int, blue: Int, dimming: Int, on: Bool) -> Data {
        wrap([
            "id": 1,
            "method": "setPilot",
            "params": [
                "state": on,
                "r": red,
                "g": green,
                "b": blue,
                "dimming": dimming
            ]
        ])
    }

    static func setPilot(_ frame: EngineFrame) -> Data {
        setPilot(red: frame.red, green: frame.green, blue: frame.blue, dimming: frame.dimming, on: true)
    }

    static func off() -> Data {
        wrap(["id": 1, "method": "setPilot", "params": ["state": false]])
    }

    static func on() -> Data {
        wrap(["id": 1, "method": "setPilot", "params": ["state": true]])
    }

    private static func wrap(_ object: [String: Any]) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }
}
