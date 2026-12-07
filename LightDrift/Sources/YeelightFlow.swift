import Foundation

enum YeelightFlow {
    static func expression(colors: [BulbColor], style: ColorStyle, speed: Double, brightness: Double) -> (String, Int)? {
        guard !colors.isEmpty else { return nil }
        let duration = max(500, min(60000, Int((speed * 1000).rounded())))
        let level = max(1, min(100, Int(brightness.rounded())))
        var frames: [String] = []
        for color in colors {
            let white = color.redByte == color.greenByte && color.greenByte == color.blueByte
            let value = color.redByte * 65536 + color.greenByte * 256 + color.blueByte
            let cool = max(1, level / 4)
            switch style {
            case .fade:
                frames.append(white ? "\(duration),2,4000,\(level)" : "\(duration),1,\(value),\(level)")
            case .jump:
                frames.append(white ? "50,2,4000,\(level)" : "50,1,\(value),\(level)")
                frames.append("\(duration - 50),7,1,2")
            case .pulse:
                let firstHalf = duration / 2
                frames.append(white ? "\(firstHalf),2,4000,\(level)" : "\(firstHalf),1,\(value),\(level)")
                frames.append(white ? "\(duration - firstHalf),2,4000,\(cool)" : "\(duration - firstHalf),1,\(value),\(cool)")
            }
        }
        return (frames.joined(separator: ","), duration)
    }
}
