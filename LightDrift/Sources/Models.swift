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
    var bulbAddress: String
    var brightness: Double
    var speed: Double
    var style: ColorStyle
    var colors: [BulbColor]
    var scenes: [LightScene]
    var autoStartSceneID: UUID?
    var keepRunningInBackground: Bool

    enum CodingKeys: String, CodingKey {
        case bulbAddress
        case brightness
        case speed
        case style
        case colors
        case scenes
        case autoStartSceneID
        case keepRunningInBackground
    }

    init(bulbAddress: String, brightness: Double, speed: Double, style: ColorStyle, colors: [BulbColor], scenes: [LightScene], autoStartSceneID: UUID?, keepRunningInBackground: Bool) {
        self.bulbAddress = bulbAddress
        self.brightness = brightness
        self.speed = speed
        self.style = style
        self.colors = colors
        self.scenes = scenes
        self.autoStartSceneID = autoStartSceneID
        self.keepRunningInBackground = keepRunningInBackground
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let fallback = AppSettings.standard
        bulbAddress = try container.decodeIfPresent(String.self, forKey: .bulbAddress) ?? fallback.bulbAddress
        brightness = try container.decodeIfPresent(Double.self, forKey: .brightness) ?? fallback.brightness
        speed = try container.decodeIfPresent(Double.self, forKey: .speed) ?? fallback.speed
        style = try container.decodeIfPresent(ColorStyle.self, forKey: .style) ?? fallback.style
        colors = try container.decodeIfPresent([BulbColor].self, forKey: .colors) ?? fallback.colors
        scenes = try container.decodeIfPresent([LightScene].self, forKey: .scenes) ?? []
        autoStartSceneID = try container.decodeIfPresent(UUID.self, forKey: .autoStartSceneID)
        keepRunningInBackground = try container.decodeIfPresent(Bool.self, forKey: .keepRunningInBackground) ?? true
    }

    static let standard = AppSettings(
        bulbAddress: "192.168.1.3",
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
        keepRunningInBackground: true
    )
}
