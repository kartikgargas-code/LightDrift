import SwiftUI
import UIKit

struct ValueWheel: View {
    let title: String
    let range: ClosedRange<Int>
    let unit: String
    @Binding var value: Double

    @Environment(\.appAccent) private var accent
    @State private var position: Int?
    @State private var haptics = UISelectionFeedbackGenerator()

    private let stepWidth: CGFloat = 16

    init(title: String, range: ClosedRange<Int>, unit: String, value: Binding<Double>) {
        self.title = title
        self.range = range
        self.unit = unit
        self._value = value
        let start = Int(min(max(value.wrappedValue.rounded(), Double(range.lowerBound)), Double(range.upperBound)))
        self._position = State(initialValue: start)
    }

    var body: some View {
        VStack(spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(title)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Spacer()
                Text("\(shownValue)\(unit)")
                    .font(.system(size: 22, weight: .bold))
                    .monospacedDigit()
            }

            ruler
        }
        .onChange(of: position) { _, newValue in
            guard let newValue else { return }
            if Int(value.rounded()) != newValue {
                value = Double(newValue)
                haptics.selectionChanged()
            }
        }
        .onChange(of: value) { _, newValue in
            let snapped = Int(min(max(newValue.rounded(), Double(range.lowerBound)), Double(range.upperBound)))
            if position != snapped {
                position = snapped
            }
        }
    }

    private var shownValue: Int {
        Int(value.rounded())
    }

    private var ruler: some View {
        GeometryReader { geo in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 0) {
                    ForEach(Array(range), id: \.self) { tickValue in
                        tick(for: tickValue)
                            .frame(width: stepWidth)
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .contentMargins(.horizontal, max(0, (geo.size.width - stepWidth) / 2), for: .scrollContent)
            .scrollTargetBehavior(.viewAligned)
            .scrollPosition(id: $position, anchor: .center)
            .overlay(alignment: .center) {
                Capsule(style: .continuous)
                    .fill(accent)
                    .frame(width: 3, height: 38)
            }
        }
        .frame(height: 48)
    }

    private func tick(for tickValue: Int) -> some View {
        let major = tickValue % 5 == 0
        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            RoundedRectangle(cornerRadius: 1)
                .fill(major ? Color.primary.opacity(0.5) : Color.secondary.opacity(0.3))
                .frame(width: major ? 2 : 1, height: major ? 24 : 12)
            Spacer(minLength: 0)
        }
    }
}
