import SwiftUI
import UIKit

/// A horizontal ruler whose fixed centre marker points at the current value.
/// All ticks are drawn in one canvas and only the visible window of them is drawn, so dragging stays smooth.
/// A drag only changes this view's own state; the value is written to the model once the finger lifts.
struct ValueWheel: View {
    let title: String
    let range: ClosedRange<Int>
    let unit: String
    let value: Double
    let onChange: (Double) -> Void

    @Environment(\.appAccent) private var accent
    @Environment(\.textScale) private var textScale
    @State private var shown: Int
    @State private var dragStart: Int?
    @State private var dragStartValue = 0
    @State private var lastHaptic = Date.distantPast
    @State private var haptics = UISelectionFeedbackGenerator()

    private let stepWidth: CGFloat = 8
    private let rowHeight: CGFloat = 56

    init(title: String, range: ClosedRange<Int>, unit: String, value: Double, onChange: @escaping (Double) -> Void) {
        self.title = title
        self.range = range
        self.unit = unit
        self.value = value
        self.onChange = onChange
        self._shown = State(initialValue: ValueWheel.snap(value, range: range))
    }

    private static func snap(_ raw: Double, range: ClosedRange<Int>) -> Int {
        Int(min(max(raw.rounded(), Double(range.lowerBound)), Double(range.upperBound)))
    }

    var body: some View {
        HStack(spacing: 8) {
            label
            ruler
            reading
        }
        .frame(height: rowHeight)
        .contentShape(Rectangle())
        .gesture(drag)
        .onChange(of: value) { _, newValue in
            guard dragStart == nil else { return }
            let snapped = ValueWheel.snap(newValue, range: range)
            guard snapped != shown else { return }
            shown = snapped
        }
        .onAppear { haptics.prepare() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(shown)\(unit)")
        .accessibilityAdjustableAction { direction in
            let next: Int
            switch direction {
            case .increment:
                next = min(range.upperBound, shown + 1)
            case .decrement:
                next = max(range.lowerBound, shown - 1)
            @unknown default:
                return
            }
            guard next != shown else { return }
            shown = next
            onChange(Double(next))
        }
    }

    private var label: some View {
        Text(title)
            .font(.system(size: 15 * textScale, weight: .medium))
            .foregroundColor(.secondary)
            .lineLimit(2)
            .minimumScaleFactor(0.7)
            .frame(width: 104, alignment: .leading)
    }

    private var reading: some View {
        Text("\(shown)\(unit)")
            .font(.system(size: 22 * textScale, weight: .bold))
            .monospacedDigit()
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .frame(width: 76, alignment: .trailing)
    }

    private var ruler: some View {
        let current = shown
        let lower = range.lowerBound
        let upper = range.upperBound
        let step = stepWidth
        let tint = accent

        return Canvas { context, size in
            let middle = size.width / 2
            let reach = Int((middle / step).rounded(.up)) + 1
            let first = max(lower, current - reach)
            let last = min(upper, current + reach)
            guard first <= last else { return }

            for tickValue in first...last {
                let x = middle + CGFloat(tickValue - current) * step
                guard x > -2, x < size.width + 2 else { continue }
                let major = tickValue % 5 == 0
                let height: CGFloat = major ? 28 : 16
                let width: CGFloat = major ? 2 : 1
                let rect = CGRect(x: x - width / 2, y: (size.height - height) / 2, width: width, height: height)
                let shade = major ? Color.primary.opacity(0.5) : Color.secondary.opacity(0.3)
                context.fill(Path(roundedRect: rect, cornerRadius: 1), with: .color(shade))
            }

            let marker = CGRect(x: middle - 1.5, y: (size.height - 46) / 2, width: 3, height: 46)
            context.fill(Path(roundedRect: marker, cornerRadius: 1.5), with: .color(tint))
        }
        .frame(height: rowHeight)
        .allowsHitTesting(false)
    }

    /// Left to right raises the value and right to left lowers it, like the ruler it draws.
    /// The model is written once when the finger lifts.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { gesture in
                if dragStart == nil {
                    dragStart = shown
                    dragStartValue = shown
                }
                guard let start = dragStart else { return }
                let steps = Int((gesture.translation.width / stepWidth).rounded())
                let next = min(max(start + steps, range.lowerBound), range.upperBound)
                guard next != shown else { return }
                shown = next
                hapticTick()
            }
            .onEnded { _ in
                dragStart = nil
                let final = shown
                guard final != dragStartValue else { return }
                onChange(Double(final))
            }
    }

    /// At most 20 ticks a second, so a fast drag never floods the haptic engine.
    private func hapticTick() {
        let now = Date()
        guard now.timeIntervalSince(lastHaptic) >= 0.05 else { return }
        lastHaptic = now
        haptics.selectionChanged()
        haptics.prepare()
    }
}

/// A vertical ruler that writes one final value when the finger lifts.
struct VerticalValueWheel: View {
    let title: String
    let range: ClosedRange<Int>
    let unit: String
    let value: Double
    let onChange: (Double) -> Void

    @Environment(\.appAccent) private var accent
    @Environment(\.textScale) private var textScale
    @State private var shown: Int
    @State private var visualValue: Double
    @State private var dragStart: Int?
    @State private var dragStartValue = 0
    @State private var lastHaptic = Date.distantPast
    @State private var haptics = UISelectionFeedbackGenerator()
    @State private var impacts = UIImpactFeedbackGenerator(style: .medium)
    private let stepHeight: CGFloat = 28

    init(title: String, range: ClosedRange<Int>, unit: String, value: Double, onChange: @escaping (Double) -> Void) {
        self.title = title
        self.range = range
        self.unit = unit
        self.value = value
        self.onChange = onChange
        self._shown = State(initialValue: Int(min(max(value.rounded(), Double(range.lowerBound)), Double(range.upperBound))))
        self._visualValue = State(initialValue: min(max(value.rounded(), Double(range.lowerBound)), Double(range.upperBound)))
    }

    var body: some View {
        GeometryReader { _ in
            VStack(spacing: 8) {
                Text(title)
                    .font(.system(size: 14 * textScale, weight: .medium))
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.center)
                    .frame(height: 36)
                ruler
                    .frame(maxHeight: .infinity)
                Text("\(shown)\(unit)")
                    .font(.system(size: 21 * textScale, weight: .bold))
                    .monospacedDigit()
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(height: 28)
            }
            .padding(12)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(RoundedRectangle(cornerRadius: ControlSize.cardRadius, style: .continuous)
                .fill(Color(UIColor.secondarySystemGroupedBackground)))
            .contentShape(Rectangle())
            .gesture(drag)
        }
        .onChange(of: value) { _, newValue in
            guard dragStart == nil else { return }
            shown = Int(min(max(newValue.rounded(), Double(range.lowerBound)), Double(range.upperBound)))
            visualValue = Double(shown)
        }
        .onAppear {
            haptics.prepare()
            impacts.prepare()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue("\(shown)\(unit)")
        .accessibilityAdjustableAction { direction in
            let next: Int
            switch direction {
            case .increment: next = min(range.upperBound, shown + 1)
            case .decrement: next = max(range.lowerBound, shown - 1)
            @unknown default: return
            }
            guard next != shown else { return }
            shown = next
            visualValue = Double(next)
            onChange(Double(next))
        }
    }

    private var ruler: some View {
        WheelNumberRuler(position: visualValue, range: range, accent: accent, stepHeight: stepHeight)
        .allowsHitTesting(false)
    }

    /// Finger movement has the opposite sign from the value: up is negative height and raises it.
    /// The list follows the finger and the value lands on a whole step.
    private var drag: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { gesture in
                if dragStart == nil {
                    dragStart = shown
                    dragStartValue = shown
                }
                guard let start = dragStart else { return }
                let steps = Int((-gesture.translation.height / stepHeight).rounded())
                let next = min(max(start + steps, range.lowerBound), range.upperBound)
                let raw = Double(start) - Double(gesture.translation.height / stepHeight)
                visualValue = min(max(raw, Double(range.lowerBound)), Double(range.upperBound))
                guard next != shown else { return }
                shown = next
                if next == range.lowerBound || next == range.upperBound {
                    hapticEnd()
                } else {
                    hapticTick()
                }
            }
            .onEnded { gesture in
                let extra = min(max(gesture.predictedEndTranslation.height - gesture.translation.height, -4 * stepHeight), 4 * stepHeight)
                let projected = gesture.translation.height + extra
                let finalSteps = Int((-projected / stepHeight).rounded())
                let final = min(max(dragStartValue + finalSteps, range.lowerBound), range.upperBound)
                dragStart = nil
                shown = final
                withAnimation(.easeOut(duration: 0.22)) { visualValue = Double(final) }
                guard final != dragStartValue else { return }
                onChange(Double(final))
            }
    }

    private func hapticTick() {
        let now = Date()
        guard now.timeIntervalSince(lastHaptic) >= 0.02 else { return }
        lastHaptic = now
        haptics.selectionChanged()
        haptics.prepare()
    }

    /// A slightly stronger tap at the smallest and the largest value, so both ends can be felt.
    private func hapticEnd() {
        lastHaptic = Date()
        impacts.impactOccurred(intensity: 0.8)
        impacts.prepare()
    }
}

/// The animated position lets projected finger motion glide to the nearest whole step.
private struct WheelNumberRuler: View, Animatable {
    var position: Double
    let range: ClosedRange<Int>
    let accent: Color
    let stepHeight: CGFloat

    var animatableData: Double {
        get { position }
        set { position = newValue }
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                RoundedRectangle(cornerRadius: ControlSize.buttonRadius, style: .continuous)
                    .fill(accent.opacity(0.32))
                    .frame(height: stepHeight + 4)
                Canvas { context, size in
                    let middle = size.height / 2
                    let reach = Int((middle / stepHeight).rounded(.up)) + 2
                    let first = max(range.lowerBound, Int(position.rounded(.down)) - reach)
                    let last = min(range.upperBound, Int(position.rounded(.up)) + reach)
                    guard first <= last else { return }
                    for tickValue in first...last {
                        // Native picker order: smaller values sit ABOVE the centre and larger ones BELOW.
                        // Dragging up slides a larger number into the band, so the value goes up.
                        let y = middle + CGFloat(Double(tickValue) - position) * stepHeight
                        guard y > -stepHeight, y < size.height + stepHeight else { continue }
                        let distance = abs(Double(tickValue) - position)
                        let shade = distance < 0.5 ? Color.primary : Color.secondary.opacity(max(0.2, 0.72 - distance * 0.18))
                        let label = Text("\(tickValue)")
                            .font(.system(size: distance < 0.5 ? 24 : 17, weight: distance < 0.5 ? .bold : .medium))
                            .foregroundColor(shade)
                        context.draw(context.resolve(label), at: CGPoint(x: size.width / 2, y: y))
                    }
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .clipped()
        }
    }
}
