import Charts
import SwiftUI

/// What a tab says instead of its content.
struct UnavailableText: View {
    let text: LocalizedStringKey

    var body: some View {
        Text(text)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.center)
            .padding(20)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// What a tab says if the history could not be read.
struct ReadFailure: View {
    let retry: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Text("기록을 불러올 수 없습니다.").foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("다시 시도", action: retry)
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The only record of a value.
struct SingleValue: View {
    let title: String
    let text: String

    var body: some View {
        Text(text).font(.title).monospacedDigit()
            .accessibilityLabel(title)
            .accessibilityValue(text)
    }
}

/// A chart with a line of text above it. VoiceOver reads the text instead of the marks.
struct ChartRow<Marks: ChartContent>: View {
    let metric: ChartMetric
    let summary: String
    /// A line below the chart.
    var note: String?
    /// What the labels above the plot say, for VoiceOver. They need room if there are any.
    var labels: String?
    let values: ClosedRange<Double>
    let times: ClosedRange<Date>
    let timeMarks: AxisMarkValues
    @ChartContentBuilder let marks: Marks

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(summary).foregroundStyle(.secondary).monospacedDigit()
            Chart { marks }
                .chartXScale(domain: times, range: .plotDimension(padding: 5))   // half a symbol
                .chartYScale(domain: metric.domain(lowest: values.lowerBound, highest: values.upperBound))
                .chartXAxis {
                    AxisMarks(values: timeMarks) { mark in
                        let date = mark.as(Date.self)
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        AxisValueLabel(
                            anchor: date.map(labelAnchor), collisionResolution: .greedy(minimumSpacing: 6),
                            verticalSpacing: 8
                        ) {
                            if let date { Text(Formatting.axisTime(date, in: times)) }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(values: metric.valueMarks) { mark in
                        AxisGridLine()
                        AxisValueLabel { if let value = mark.as(Double.self) { Text(metric.text(value)) } }
                    }
                }
                .frame(height: 140)
                .padding(.top, labels == nil ? 0 : 12)
            if let note { Text(note).font(.callout).foregroundStyle(.secondary) }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isImage)
        .accessibilityLabel(metric.title)
        .accessibilityValue([summary, labels, note].compactMap(\.self).joined(separator: ". "))
    }
    /// Labels that do not fit are hidden. Near an end of the axis one fits only on the inner side.
    private func labelAnchor(_ date: Date) -> UnitPoint {
        let position = date.timeIntervalSince(times.lowerBound) / times.upperBound.timeIntervalSince(times.lowerBound)
        return position < 0.1 ? .topLeading : position > 0.9 ? .topTrailing : .top
    }
}
