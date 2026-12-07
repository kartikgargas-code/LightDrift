import SwiftUI
import UIKit

struct ColorTile: View {
    let color: Color

    var body: some View {
        RoundedRectangle(cornerRadius: 14, style: .continuous)
            .fill(color)
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: .infinity)
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .accessibilityLabel("Color")
    }
}

struct ColorGrid: View {
    let colors: [BulbColor]
    let maxCount: Int
    let binding: (UUID) -> Binding<Color>
    let onAdd: () -> Void
    let onDuplicate: (UUID) -> Void
    let onMoveLeft: (UUID) -> Void
    let onMoveRight: (UUID) -> Void
    let onDelete: (UUID) -> Void

    @State private var picking: PickedColor?

    private struct PickedColor: Identifiable {
        let id: UUID
    }

    private var columns: [GridItem] {
        [GridItem(.adaptive(minimum: 64, maximum: 88), spacing: 12, alignment: .leading)]
    }

    var body: some View {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
            ForEach(colors) { color in
                colorTile(color)
            }

            if colors.count < maxCount {
                addTile
            }
        }
        .sheet(item: $picking) { item in
            SystemColorPicker(color: binding(item.id))
        }
    }

    /// A plain button: a tap opens Apple's own color picker, the long press opens the menu.
    private func colorTile(_ color: BulbColor) -> some View {
        Button {
            picking = PickedColor(id: color.id)
        } label: {
            ColorTile(color: color.color)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Opens the color picker")
        .contextMenu {
            Button {
                onDuplicate(color.id)
            } label: {
                Label("Duplicate", systemImage: "plus.square.on.square")
            }

            Button {
                onMoveLeft(color.id)
            } label: {
                Label("Move left", systemImage: "arrow.left")
            }
            .disabled(colors.first?.id == color.id)

            Button {
                onMoveRight(color.id)
            } label: {
                Label("Move right", systemImage: "arrow.right")
            }
            .disabled(colors.last?.id == color.id)

            Button(role: .destructive) {
                onDelete(color.id)
            } label: {
                Label("Delete", systemImage: "trash")
            }
        }
    }

    private var addTile: some View {
        Button {
            onAdd()
        } label: {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(UIColor.secondarySystemBackground))
                .aspectRatio(1, contentMode: .fit)
                .frame(maxWidth: .infinity)
                .overlay {
                    Image(systemName: "plus")
                        .font(.title2.weight(.semibold))
                        .foregroundColor(.secondary)
                }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Add a color")
    }
}

/// Apple's own color picker, wrapped so a plain button can open it.
/// Every change is written straight through, and its own close button dismisses it.
struct SystemColorPicker: UIViewControllerRepresentable {
    @Binding var color: Color

    func makeUIViewController(context: Context) -> UIColorPickerViewController {
        let picker = UIColorPickerViewController()
        picker.supportsAlpha = false
        picker.selectedColor = UIColor(color)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIColorPickerViewController, context: Context) {
        context.coordinator.color = $color
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(color: $color)
    }

    final class Coordinator: NSObject, UIColorPickerViewControllerDelegate {
        var color: Binding<Color>

        init(color: Binding<Color>) {
            self.color = color
        }

        func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) {
            self.color.wrappedValue = Color(color)
        }
    }
}

struct FollowsControl: View {
    @Binding var followsMain: Bool
    @Environment(\.appAccent) private var accent
    @Environment(\.textScale) private var textScale

    var body: some View {
        HStack(spacing: 8) {
            segment("Main", selected: followsMain) { followsMain = true }
            segment("My", selected: !followsMain) { followsMain = false }
        }
    }

    private func segment(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 20 * textScale, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 48)
                .foregroundColor(selected ? .white : .primary)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(selected ? accent : Color(UIColor.secondarySystemBackground))
                )
        }
        .buttonStyle(.plain)
    }
}

struct StyleSelector: View {
    @Binding var style: ColorStyle
    @Environment(\.appAccent) private var accent
    @Environment(\.textScale) private var textScale

    var body: some View {
        HStack(spacing: 8) {
            ForEach(ColorStyle.allCases) { option in
                Button {
                    style = option
                } label: {
                    Text(option.label)
                        .font(.system(size: 20 * textScale, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .foregroundColor(style == option ? Color.white : Color.primary)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(style == option ? accent : Color(UIColor.secondarySystemBackground))
                        )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.vertical, 4)
    }
}

struct AccentOption: Identifiable {
    let name: String
    let color: BulbColor

    var id: String { name }

    static let all: [AccentOption] = [
        AccentOption(name: "Green", color: BulbColor(red: 52, green: 199, blue: 89)),
        AccentOption(name: "Blue", color: BulbColor(red: 0, green: 122, blue: 255)),
        AccentOption(name: "Purple", color: BulbColor(red: 175, green: 82, blue: 222)),
        AccentOption(name: "Pink", color: BulbColor(red: 255, green: 45, blue: 85)),
        AccentOption(name: "Red", color: BulbColor(red: 255, green: 59, blue: 48)),
        AccentOption(name: "Orange", color: BulbColor(red: 255, green: 149, blue: 0)),
        AccentOption(name: "Yellow", color: BulbColor(red: 255, green: 204, blue: 0)),
        AccentOption(name: "Teal", color: BulbColor(red: 48, green: 176, blue: 199))
    ]
}

struct AccentSquares: View {
    @Binding var color: Color
    @Environment(\.textScale) private var textScale

    var body: some View {
        HStack(spacing: 6) {
            ForEach(AccentOption.all) { option in
                Button {
                    color = option.color.color
                } label: {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(option.color.color)
                        .aspectRatio(1, contentMode: .fit)
                        .frame(maxWidth: .infinity)
                        .overlay {
                            if isChosen(option) {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 14 * textScale, weight: .bold))
                                    .foregroundColor(.white)
                            }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(option.name)
            }
        }
    }

    private func isChosen(_ option: AccentOption) -> Bool {
        let chosen = BulbColor(color: color)
        return abs(chosen.red - option.color.red) < 4
            && abs(chosen.green - option.color.green) < 4
            && abs(chosen.blue - option.color.blue) < 4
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
