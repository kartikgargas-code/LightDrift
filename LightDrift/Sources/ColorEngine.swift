import Foundation

struct EngineFrame {
    var red: Int
    var green: Int
    var blue: Int
    var dimming: Int
}

enum ColorEngine {
    static func frame(colors: [BulbColor], style: ColorStyle, speed: Double, brightness: Double, elapsed: Double) -> EngineFrame? {
        guard !colors.isEmpty else { return nil }

        let secondsPerColor = max(2, min(60, speed))
        let baseDim = Int(max(10, min(100, brightness)).rounded())

        guard colors.count > 1 else {
            let only = colors[0]
            return EngineFrame(red: only.redByte, green: only.greenByte, blue: only.blueByte, dimming: baseDim)
        }

        let position = max(0, elapsed) / secondsPerColor
        let whole = floor(position)
        let count = Double(colors.count)
        let index = Int(whole.truncatingRemainder(dividingBy: count))
        let progress = position - whole
        let current = colors[index]
        let next = colors[(index + 1) % colors.count]

        switch style {
        case .jump:
            return EngineFrame(red: current.redByte, green: current.greenByte, blue: current.blueByte, dimming: baseDim)
        case .fade:
            let blend = smoothStep(progress)
            return EngineFrame(
                red: mix(current.redByte, next.redByte, blend),
                green: mix(current.greenByte, next.greenByte, blend),
                blue: mix(current.blueByte, next.blueByte, blend),
                dimming: baseDim
            )
        case .pulse:
            let swell = sin(Double.pi * progress)
            let factor = 0.15 + 0.85 * swell
            let dim = Int((Double(baseDim) * factor).rounded())
            return EngineFrame(
                red: current.redByte,
                green: current.greenByte,
                blue: current.blueByte,
                dimming: max(10, min(100, dim))
            )
        }
    }

    private static func smoothStep(_ value: Double) -> Double {
        let clamped = max(0, min(1, value))
        return clamped * clamped * (3 - 2 * clamped)
    }

    private static func mix(_ from: Int, _ to: Int, _ fraction: Double) -> Int {
        Int((Double(from) + (Double(to) - Double(from)) * fraction).rounded())
    }
}
