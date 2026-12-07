import SwiftUI
import UIKit

/// A horizontal ruler under a fixed centre marker.
/// It keeps its own position so that a value update arriving from elsewhere can never restart or interrupt a drag.
struct ValueWheel: View {
    let title: String
    let range: ClosedRange<Int>
    let unit: String
    let value: Double
    let onChange: (Double) -> Void

    @Environment(\.appAccent) private var accent
    @Environment(\.textScale) private var textScale
    @State private var position: Int?
    @State private var shown: Int
    @State private var pending: Task<Void, Never>?
    @State private var haptics = UISelectionFeedbackGenerator()

    private let stepWidth: CGFloat = 18

    init(title: String, range: ClosedRange<Int>, unit: String, value: Double, onChange: @escaping (Double) -> Void) {
        self.title = title
        self.range = range
        self.unit = unit
        self.value = value
        self.onChange = onChange
        let start = ValueWheel.snap(value, range: range)
        self._shown = State(initialValue: start)
        self._position = State(initialValue: start)
    }

    private static func snap(_ raw: Double, range: ClosedRange<Int>) -> Int {
        Int(min(max(raw.rounded(), Double(range.lowerBound)), Double(range.upperBound)))
    }

    var body: some View {
        VStack(spacing: 2) {
            heading
            ruler
        }
        .onChange(of: position) { _, newValue in
            guard let newValue, newValue != shown else { return }
            shown = newValue
            haptics.selectionChanged()
            scheduleCommit(newValue)
        }
        .onChange(of: value) { _, newValue in
            // Ignore the echo of our own change, and never move the ruler while a drag is still settling.
            guard pending == nil else { return }
            let snapped = ValueWheel.snap(newValue, range: range)
            guard snapped != shown else { return }
            shown = snapped
            position = snapped
        }
        .onAppear {
            haptics.prepare()
        }
    }

    private var heading: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(title)
                .font(.subheadline)
                .foregroundColor(.secondary)
                .lineLimit(1)
            Spacer(minLength: 8)
            Text("\(shown)\(unit)")
                .font(.system(size: 22 * textScale, weight: .bold))
                .monospacedDigit()
        }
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
                    .frame(width: 3, height: 46)
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .frame(height: 56)
    }

    private func tick(for tickValue: Int) -> some View {
        let major = tickValue % 5 == 0
        return VStack(spacing: 0) {
            Spacer(minLength: 0)
            RoundedRectangle(cornerRadius: 1)
                .fill(major ? Color.primary.opacity(0.5) : Color.secondary.opacity(0.3))
                .frame(width: major ? 2 : 1, height: major ? 30 : 16)
            Spacer(minLength: 0)
        }
    }

    /// One short write after the wheel settles, so live updates never rebuild the screen mid-drag.
    private func scheduleCommit(_ newValue: Int) {
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            if Task.isCancelled { return }
            pending = nil
            onChange(Double(newValue))
        }
    }
}
