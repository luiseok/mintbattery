import Charts
import SwiftUI

/// Shows the result of a query, or that there is none.
struct QueryContent<Value: Sendable, Content: View>: View {
    let query: Query<Value>
    @ViewBuilder let content: (Value) -> Content

    var body: some View {
        switch query.state {
        case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed: UnavailableText(text: "기록을 읽을 수 없습니다.")
        case .loaded(let value): content(value)
        }
    }
}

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

    private var span: TimeInterval { times.upperBound.timeIntervalSince(times.lowerBound) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(summary).foregroundStyle(.secondary).monospacedDigit()
            Chart { marks }
                .chartXScale(domain: times, range: .plotDimension(padding: 5))   // half a symbol
                .chartYScale(domain: metric.domain(lowest: values.lowerBound, highest: values.upperBound))
                .chartXAxis {
                    AxisMarks(preset: .aligned, values: timeMarks) { mark in
                        AxisGridLine(stroke: StrokeStyle(lineWidth: 0.5))
                        AxisValueLabel(verticalSpacing: 8) {
                            if let date = mark.as(Date.self) { Text(Formatting.axisTime(date, span: span)) }
                        }
                    }
                }
                .chartYAxis {
                    AxisMarks(values: .automatic(desiredCount: 4)) { mark in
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
}
