import SwiftUI

struct ColorRow: View {
    let binding: Binding<Color>

    var body: some View {
        HStack(spacing: 12) {
            RoundedRectangle(cornerRadius: 8)
                .fill(binding.wrappedValue)
                .frame(width: 34, height: 34)
                .overlay(
                    RoundedRectangle(cornerRadius: 8)
                        .stroke(Color.secondary.opacity(0.3))
                )
            ColorPicker("Color", selection: binding, supportsOpacity: false)
                .labelsHidden()
            Spacer()
        }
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
