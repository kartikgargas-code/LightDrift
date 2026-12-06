import Foundation

enum YeelightFlow {
    static func expression(colors: [BulbColor], style: ColorStyle, speed: Double, brightness: Double) -> (String, Int)? {
        guard !colors.isEmpty else { return nil }
        let duration = max(500, min(60000, Int((speed * 1000).rounded())))
        let level = max(1, min(100, Int(brightness.rounded())))
        var frames: [String] = []
        for color in colors {
            let value = color.redByte * 65536 + color.greenByte * 256 + color.blueByte
            switch style {
            case .fade:
                frames.append("\(duration),1,\(value),\(level)")
            case .jump:
                frames.append("50,1,\(value),\(level)")
                frames.append("\(duration - 50),7,1,2")
            case .pulse:
                let firstHalf = duration / 2
                frames.append("\(firstHalf),1,\(value),\(level)")
                frames.append("\(duration - firstHalf),1,\(value),\(max(1, level / 4))")
            }
        }
        return (frames.joined(separator: ","), duration)
    }
}
