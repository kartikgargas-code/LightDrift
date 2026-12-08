import Foundation
import SwiftUI
import UIKit

struct BulbColor: Codable, Identifiable, Equatable {
    var id: UUID
    var red: Double
    var green: Double
    var blue: Double

    init(id: UUID = UUID(), red: Double, green: Double, blue: Double) {
        self.id = id
        self.red = min(max(red, 0), 255)
        self.green = min(max(green, 0), 255)
        self.blue = min(max(blue, 0), 255)
    }

    init(id: UUID = UUID(), color: Color) {
        let ui = UIColor(color)
        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 1
        if ui.getRed(&r, green: &g, blue: &b, alpha: &a) {
            self.init(id: id, red: Double(r) * 255, green: Double(g) * 255, blue: Double(b) * 255)
        } else {
            var white: CGFloat = 1
            ui.getWhite(&white, alpha: &a)
            self.init(id: id, red: Double(white) * 255, green: Double(white) * 255, blue: Double(white) * 255)
        }
    }

    var redByte: Int { Int(red.rounded()) }
    var greenByte: Int { Int(green.rounded()) }
    var blueByte: Int { Int(blue.rounded()) }

    var color: Color {
        Color(red: red / 255, green: green / 255, blue: blue / 255)
    }

    mutating func update(from newColor: Color) {
        let fresh = BulbColor(id: id, color: newColor)
        red = fresh.red
        green = fresh.green
        blue = fresh.blue
    }
}

enum ColorStyle: String, Codable, CaseIterable, Identifiable {
    case fade
    case jump
    case pulse

    var id: String { rawValue }

    var label: String {
        switch self {
        case .fade:
            return "Fade"
        case .jump:
            return "Jump"
        case .pulse:
            return "Pulse"
        }
    }

    var detail: String {
        switch self {
        case .fade:
            return "Colors blend smoothly into each other."
        case .jump:
            return "The bulb changes color instantly."
        case .pulse:
            return "Each color dims up and down, then the next one starts."
        }
    }
}

enum BulbKind: String, Codable, CaseIterable, Identifiable {
    case wiz
    case yeelight

    var id: String { rawValue }

    var label: String {
        switch self {
        case .wiz:
            return "WiZ"
        case .yeelight:
            return "Yeelight"
        }
    }

    var defaultAddress: String {
        switch self {
        case .wiz:
            return "192.168.1.3"
        case .yeelight:
            return "192.168.1.14"
        }
    }
}

struct BulbDevice: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var address: String
    var kind: BulbKind
    var isInScene: Bool
    var mac: String?
    var followsMain = true
    var ownColor = BulbColor(red: 255, green: 214, blue: 170)
    var ownColors = [BulbColor(red: 255, green: 214, blue: 170)]
    var ownStyle: ColorStyle = .fade
    var ownSpeed: Double = 10
    var ownBrightness: Double = 100
    var isHeldOff = false

    init(id: UUID = UUID(), name: String, address: String, kind: BulbKind, isInScene: Bool = true, mac: String? = nil) {
        self.id = id
        self.name = name
        self.address = address
        self.kind = kind
        self.isInScene = isInScene
        self.mac = mac
    }

    enum CodingKeys: String, CodingKey {
        case id, name, address, kind, isInScene, mac, followsMain, ownColor, ownColors, ownStyle, ownSpeed, ownBrightness, isHeldOff
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UUID.self, forKey: .id)
        name = try values.decode(String.self, forKey: .name)
        address = try values.decode(String.self, forKey: .address)
        kind = try values.decode(BulbKind.self, forKey: .kind)
        isInScene = try values.decodeIfPresent(Bool.self, forKey: .isInScene) ?? true
        mac = try values.decodeIfPresent(String.self, forKey: .mac)
        followsMain = try values.decodeIfPresent(Bool.self, forKey: .followsMain) ?? isInScene
        ownColor = try values.decodeIfPresent(BulbColor.self, forKey: .ownColor) ?? BulbColor(red: 255, green: 214, blue: 170)
        ownColors = try values.decodeIfPresent([BulbColor].self, forKey: .ownColors) ?? [ownColor]
        ownStyle = try values.decodeIfPresent(ColorStyle.self, forKey: .ownStyle) ?? .fade
        ownSpeed = try values.decodeIfPresent(Double.self, forKey: .ownSpeed) ?? 10
        ownBrightness = try values.decodeIfPresent(Double.self, forKey: .ownBrightness) ?? 100
        isHeldOff = try values.decodeIfPresent(Bool.self, forKey: .isHeldOff) ?? false
    }
}

enum TextSizeChoice: String, Codable, CaseIterable, Identifiable {
    case small
    case medium
    case large
    case extraLarge

    var id: String { rawValue }

    var label: String {
        switch self {
        case .small:
            return "Small"
        case .medium:
            return "Medium"
        case .large:
            return "Large"
        case .extraLarge:
            return "Extra large"
        }
    }

    var scale: CGFloat {
        switch self {
        case .small:
            return 0.9
        case .medium:
            return 1.0
        case .large:
            return 1.15
        case .extraLarge:
            return 1.3
        }
    }

    var dynamicType: DynamicTypeSize {
        switch self {
        case .small:
            return .small
        case .medium:
            return .large
        case .large:
            return .xLarge
        case .extraLarge:
            return .xxLarge
        }
    }
}

enum ControlMode: String, Codable, CaseIterable, Identifiable {
    case scene
    case oneColor
    var id: String { rawValue }
    var label: String { self == .scene ? "Scene" : "One color" }
}

enum RunIntent: String, Codable {
    case stoppedByMe
    case runningScene
}

struct LightScene: Codable, Identifiable, Equatable {
    var id: UUID
    var name: String
    var colors: [BulbColor]
    var style: ColorStyle
    var speed: Double
    var brightness: Double

    init(id: UUID = UUID(), name: String, colors: [BulbColor], style: ColorStyle, speed: Double, brightness: Double) {
        self.id = id
        self.name = name
        self.colors = colors
        self.style = style
        self.speed = speed
        self.brightness = brightness
    }
}

struct AppSettings: Codable {
    var bulbs: [BulbDevice]
    var mode: ControlMode = .scene
    var mainColor: BulbColor = BulbColor(red: 255, green: 214, blue: 170)
    var brightness: Double
    var speed: Double
    var style: ColorStyle
    var colors: [BulbColor]
    var scenes: [LightScene]
    var autoStartSceneID: UUID?
    var keepRunningInBackground: Bool
    var runIntent: RunIntent
    var lastSceneID: UUID?
    var lastSceneName: String
    var resumeLastScene: Bool
    var accentColor: BulbColor
    var textSize: TextSizeChoice = .medium

    enum CodingKeys: String, CodingKey {
        case bulbs
        case mode
        case mainColor
        case brightness
        case speed
        case style
        case colors
        case scenes
        case autoStartSceneID
        case keepRunningInBackground
        case runIntent
        case lastSceneID
        case lastSceneName
        case resumeLastScene
        case accentColor
        case textSize
    }

    init(bulbs: [BulbDevice], brightness: Double, speed: Double, style: ColorStyle, colors: [BulbColor], scenes: [LightScene], autoStartSceneID: UUID?, keepRunningInBackground: Bool, runIntent: RunIntent, lastSceneID: UUID?, lastSceneName: String, resumeLastScene: Bool, accentColor: BulbColor) {
        self.bulbs = bulbs
        self.brightness = brightness
        self.speed = speed
        self.style = style
        self.colors = colors
        self.scenes = scenes
        self.autoStartSceneID = autoStartSceneID
        self.keepRunningInBackground = keepRunningInBackground
        self.runIntent = runIntent
        self.lastSceneID = lastSceneID
        self.lastSceneName = lastSceneName
        self.resumeLastScene = resumeLastScene
        self.accentColor = accentColor
    }

    private enum LegacyKeys: String, CodingKey {
        case bulbAddress
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        let fallback = AppSettings.standard
        let legacyAddress = try legacy.decodeIfPresent(String.self, forKey: .bulbAddress)
        if let stored = try container.decodeIfPresent([BulbDevice].self, forKey: .bulbs) {
            bulbs = stored
        } else if let legacyAddress = legacyAddress, !legacyAddress.isEmpty {
            bulbs = [BulbDevice(name: "WiZ bulb", address: legacyAddress, kind: .wiz)]
        } else {
            bulbs = []
        }
        mode = try container.decodeIfPresent(ControlMode.self, forKey: .mode) ?? .scene
        mainColor = try container.decodeIfPresent(BulbColor.self, forKey: .mainColor) ?? fallback.mainColor
        brightness = try container.decodeIfPresent(Double.self, forKey: .brightness) ?? fallback.brightness
        speed = try container.decodeIfPresent(Double.self, forKey: .speed) ?? fallback.speed
        style = try container.decodeIfPresent(ColorStyle.self, forKey: .style) ?? fallback.style
        colors = try container.decodeIfPresent([BulbColor].self, forKey: .colors) ?? fallback.colors
        scenes = try container.decodeIfPresent([LightScene].self, forKey: .scenes) ?? []
        autoStartSceneID = try container.decodeIfPresent(UUID.self, forKey: .autoStartSceneID)
        keepRunningInBackground = try container.decodeIfPresent(Bool.self, forKey: .keepRunningInBackground) ?? false
        runIntent = try container.decodeIfPresent(RunIntent.self, forKey: .runIntent) ?? .stoppedByMe
        lastSceneID = try container.decodeIfPresent(UUID.self, forKey: .lastSceneID)
        lastSceneName = try container.decodeIfPresent(String.self, forKey: .lastSceneName) ?? "My colors"
        resumeLastScene = try container.decodeIfPresent(Bool.self, forKey: .resumeLastScene) ?? true
        accentColor = try container.decodeIfPresent(BulbColor.self, forKey: .accentColor) ?? fallback.accentColor
        textSize = try container.decodeIfPresent(TextSizeChoice.self, forKey: .textSize) ?? .medium
    }

    static let standard = AppSettings(
        bulbs: [],
        brightness: 100,
        speed: 10,
        style: .fade,
        colors: [
            BulbColor(red: 255, green: 214, blue: 170),
            BulbColor(red: 120, green: 180, blue: 255),
            BulbColor(red: 170, green: 120, blue: 255),
            BulbColor(red: 120, green: 255, blue: 200)
        ],
        scenes: [],
        autoStartSceneID: nil,
        keepRunningInBackground: false,
        runIntent: .stoppedByMe,
        lastSceneID: nil,
        lastSceneName: "My colors",
        resumeLastScene: true,
        accentColor: BulbColor(red: 0, green: 122, blue: 255)
    )
}

private struct AppAccentKey: EnvironmentKey {
    static let defaultValue: Color = .accentColor
}

private struct TextScaleKey: EnvironmentKey {
    static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
    var appAccent: Color {
        get { self[AppAccentKey.self] }
        set { self[AppAccentKey.self] = newValue }
    }

    var textScale: CGFloat {
        get { self[TextScaleKey.self] }
        set { self[TextScaleKey.self] = newValue }
    }
}
