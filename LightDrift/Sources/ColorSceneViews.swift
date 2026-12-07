import SwiftUI
import UIKit

struct ColorRow: View {
    let binding: Binding<Color>

    var body: some View {
        HStack {
            ColorPicker("Color", selection: binding, supportsOpacity: false)
                .labelsHidden()
                .accessibilityLabel("Color")
            Spacer()
        }
    }
}

struct StyleSelector: View {
    @Binding var style: ColorStyle

    var body: some View {
        HStack(spacing: 8) {
            ForEach(ColorStyle.allCases) { option in
                Button {
                    style = option
                } label: {
                    Text(option.label)
                        .font(.body)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundColor(style == option ? Color.white : Color.primary)
                        .background(
                            RoundedRectangle(cornerRadius: 10)
                                .fill(style == option ? Color.accentColor : Color(UIColor.secondarySystemBackground))
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
    }
}

struct SceneRow: View {
    @ObservedObject var model: AppModel
    let scene: LightScene

    var body: some View {
        HStack(spacing: 10) {
            Button {
                model.runScene(scene)
            } label: {
                HStack(spacing: 10) {
                    Circle()
                        .fill(previewGradient)
                        .frame(width: 28, height: 28)

                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            Text(scene.name)
                                .foregroundColor(.primary)
                            if model.isRunning && model.runningSceneID == scene.id {
                                Text("Playing")
                                    .font(.caption2)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Capsule().fill(Color.yellow.opacity(0.35)))
                            }
                        }
                        Text("\(scene.style.label) · \(Int(scene.speed)) sec each")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .buttonStyle(.borderless)

            Spacer()

            Button {
                model.toggleAutoStart(scene.id)
            } label: {
                Image(systemName: model.settings.autoStartSceneID == scene.id ? "star.fill" : "star")
                    .foregroundColor(model.settings.autoStartSceneID == scene.id ? .yellow : .secondary)
            }
            .buttonStyle(.borderless)
        }
    }

    private var previewGradient: LinearGradient {
        let colors: [Color] = scene.colors.isEmpty ? [Color.gray] : scene.colors.map { $0.color }
        return LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}
