import Charts
import History
import Monitoring
import SwiftUI

/// How the battery and the SSD of the shown device changed since the first record.
struct HistoryView: View {
    let model: AppModel
    let store: HistoryStore
    @State private var query = Query<HistoryContent>()

    private struct Request: Equatable {
        let source: HistorySource
        let revision, attempt: Int
    }

    /// Nil while nobody can see it.
    private var request: Request? {
        model.revisionToShow.map { Request(source: model.shownHistory, revision: $0, attempt: query.attempt) }
    }

    var body: some View {
        Group {
            switch query.state {
            case .loading: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed: ReadFailure { query.retry() }
            case .loaded(let content): form(content)
            }
        }
        .task(id: request) {
            guard let request else { return }
            await query.run { [store] in try HistoryContent.read(store, request.source, now: .now) }
        }
    }

    private func form(_ content: HistoryContent) -> some View {
        let showsBattery = model.shown != .thisMac || content.showsBattery(hasBattery: model.mac.hasBattery)
        return Form {
            if showsBattery {
                batterySection(.health, content.health, in: content)
                batterySection(.cycles, content.cycles, in: content)
            }
            // Phones do not tell.
            if model.shown == .thisMac || !content.storage.isEmpty {
                section(.bytesWritten, content.bytesWritten, times: content.storageTimes)
            }
            if showsBattery && !content.battery.isEmpty { batteryTable(content.battery) }
            if !content.storage.isEmpty { storageTable(content.storage) }
        }
        .formStyle(.grouped)
    }

    private func batterySection(
        _ metric: ChartMetric, _ series: HistoryContent.Series, in content: HistoryContent
    ) -> some View {
        section(
            metric, series, times: content.batteryTimes, isAfterChange: content.hasBatteryChanged,
            changes: content.batteryChangedAt)
    }

    private func section(
        _ metric: ChartMetric, _ series: HistoryContent.Series, times: ClosedRange<Date>?,
        isAfterChange: Bool = false, changes: [Date] = []
    ) -> some View {
        Section(metric.title) {
            switch series.state {
            case .empty:
                Text("아직 기록이 없습니다.").foregroundStyle(.secondary)
            case .single(let point):
                VStack(alignment: .leading, spacing: 2) {
                    SingleValue(title: metric.title, text: metric.text(point.value, isEstimated: point.isEstimated))
                    Text("기록이 더 쌓이면 그래프가 표시됩니다.").foregroundStyle(.secondary)
                }
            case .chart(let points):
                let summary = series.summaryText(metric, isAfterChange: isAfterChange)
                let notes = [
                    points.contains(where: \.isEstimated) ? String(localized: "속이 빈 원은 추정값입니다.") : nil,
                    series.leavesOutRecords ? String(localized: "측정 시각이 맞지 않는 기록은 아래 표에만 표시됩니다.") : nil,
                ].compactMap(\.self)
                if let times, !points.isEmpty {
                    HistoryChart(
                        metric: metric, points: points, changes: changes, times: times, summary: summary,
                        note: notes.isEmpty ? nil : notes.joined(separator: " "))
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(summary).monospacedDigit()
                        ForEach(notes, id: \.self) { Text($0) }
                    }
                    .foregroundStyle(.secondary)
                }
            }
        }
    }

    private func batteryTable(_ rows: [HistorySeries.Row]) -> some View {
        RecordTable(
            title: "배터리",
            columns: [String(localized: "성능 최대치"), String(localized: "사이클 수"), String(localized: "배터리 상태")],
            records: rows, time: \.record.measurement.measuredAt, isAfterChange: \.startsBattery
        ) { row in
            [
                row.health.map { Formatting.health($0.percent, isEstimated: $0.isEstimated) },
                row.record.measurement.cycleCount.map { Formatting.times($0) },
                row.record.measurement.osCondition.map { Formatting.condition($0) },
            ]
        }
    }

    private func storageTable(_ rows: [StorageMeasurement]) -> some View {
        RecordTable(
            title: "SSD", columns: [String(localized: "누적 쓰기량"), String(localized: "수명 사용률")],
            records: rows, time: \.measuredAt
        ) { row in
            [Formatting.bytes(row.reading.bytesWritten), Formatting.percent(Double(row.reading.percentageUsed))]
        }
    }
}

private struct HistoryChart: View {
    let metric: ChartMetric
    let points: [HistoryContent.Point]
    let changes: [Date]
    let times: ClosedRange<Date>
    let summary: String
    let note: String?

    var body: some View {
        let values = points.map(\.value)
        ChartRow(
            metric: metric, summary: summary, note: note,
            labels: changes.isEmpty ? nil : changes
                .map { String(localized: "배터리 교체 감지: \(Formatting.recordedAt($0))") }.joined(separator: ", "),
            values: (values.min() ?? 0)...(values.max() ?? 0), times: times, timeMarks: .automatic(desiredCount: 4)
        ) {
            ForEach(changes.indices, id: \.self) { number in
                RuleMark(x: .value("시각", changes[number]))
                    .foregroundStyle(Color.secondary)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                    .annotation(
                        position: .top, spacing: 2,
                        overflowResolution: .init(x: .fit(to: .chart), y: .disabled)
                    ) {
                        Text("배터리 교체 감지").font(.caption).foregroundStyle(.secondary)
                    }
            }
            ForEach(points) { point in
                if point.isEstimated {
                    PointMark(x: .value("시각", point.at), y: .value(metric.title, point.value))
                        .symbol(.circle.strokeBorder(lineWidth: 1.5))
                } else {
                    if let line = point.line {
                        LineMark(
                            x: .value("시각", point.at), y: .value(metric.title, point.value),
                            series: .value("선", line))
                    }
                    if point.isMarked {
                        PointMark(x: .value("시각", point.at), y: .value(metric.title, point.value)).symbolSize(20)
                    }
                }
            }
        }
    }
}

/// Records with the time in the first column. A value that a record lacks is left blank.
private struct RecordTable<Record: Identifiable>: View {
    let title: LocalizedStringKey
    let columns: [String]
    /// Newest first.
    let records: [Record]
    let time: KeyPath<Record, Date>
    var isAfterChange: KeyPath<Record, Bool>?
    /// One text for each column.
    let values: (Record) -> [String?]
    /// A form builds all its rows at once, which takes seconds for the records of some years.
    @State private var limit = 50

    var body: some View {
        let rows = records.prefix(limit).map { (record: $0, values: values($0)) }
        let widths = columns.indices.map { column in
            Self.longestWord(Set(rows.compactMap { $0.values[column] } + [columns[column]]))
        }
        Section(title) {
            line(String(localized: "측정 일시"), columns, widths)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)   // every row names its values
            ForEach(rows, id: \.record.id) { record, values in
                row(Formatting.recordedAt(record[keyPath: time]), values, widths)
                // Between this record and the older one below it.
                if let isAfterChange, record[keyPath: isAfterChange] {
                    Text("배터리 교체 감지").foregroundStyle(.secondary)
                }
            }
            if records.count > limit { Button("이전 기록 더 보기") { limit += 200 } }
        }
    }

    /// The width of the longest word, such as "Recommended". In a narrower column it would be broken.
    private static func longestWord(_ texts: Set<String>) -> CGFloat {
        let font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        return texts.flatMap { $0.split(separator: " ") }
            .map { (String($0) as NSString).size(withAttributes: [.font: font]).width.rounded(.up) }.max() ?? 0
    }

    private func row(_ time: String, _ values: [String?], _ widths: [CGFloat]) -> some View {
        line(time, values, widths)
            .monospacedDigit()
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isStaticText)
            .accessibilityLabel(time)
            .accessibilityValue(
                zip(columns, values).compactMap { title, value in value.map { "\(title) \($0)" } }
                    .joined(separator: ", "))
    }

    private func line(_ time: String, _ values: [String?], _ widths: [CGFloat]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            // On one line if there is room; date and time below each other in the smallest window.
            Text(time).frame(minWidth: 85, maxWidth: 165, alignment: .leading).layoutPriority(1)
            ForEach(values.indices, id: \.self) {
                Text(values[$0] ?? "").frame(minWidth: max(58, widths[$0]), maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
