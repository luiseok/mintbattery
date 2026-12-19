import Charts
import History
import Monitoring
import SwiftUI

/// How the battery and the SSD changed since the first record.
struct HistoryView: View {
    let mac: MacMonitor
    let store: HistoryStore
    @State private var query = Query<HistoryContent>()

    var body: some View {
        QueryContent(query: query) { content in
            Form {
                if mac.hasBattery != false {
                    section(.health, content.health, changes: content.batteryChangedAt)
                    section(.cycles, content.cycles, changes: content.batteryChangedAt)
                }
                section(.bytesWritten, content.bytesWritten)
                if mac.hasBattery != false && !content.battery.isEmpty { batteryTable(content.battery) }
                if !content.storage.isEmpty { storageTable(content.storage) }
            }
            .formStyle(.grouped)
        }
        .task(id: mac.historyRevision) {
            await query.run { [store, identity = mac.identity] in try HistoryContent.read(store, identity) }
        }
    }

    private func section(
        _ metric: ChartMetric, _ state: ChartState<HistoryContent.Point>, changes: [Date] = []
    ) -> some View {
        Section(metric.title) {
            switch state {
            case .empty:
                Text("아직 기록이 없습니다.").foregroundStyle(.secondary)
            case .single(let point):
                VStack(alignment: .leading, spacing: 2) {
                    SingleValue(title: metric.title, text: metric.text(point.value, isEstimated: point.isEstimated))
                    Text("값이 바뀌면 여기에 쌓입니다.").foregroundStyle(.secondary)
                }
            case .chart(let points):
                HistoryChart(metric: metric, points: points, changes: changes)
            }
        }
    }

    private func batteryTable(_ rows: [BatteryMeasurement]) -> some View {
        RecordTable(
            title: "배터리",
            columns: [String(localized: "성능 상태"), String(localized: "사이클"), String(localized: "배터리 상태")],
            rows: rows.map { row in
                RecordTable.Row(id: row.id, at: row.measuredAt, values: [
                    row.health.map { Formatting.health($0.percent, isEstimated: $0.isEstimated) },
                    row.cycleCount.map { Formatting.times($0) },
                    row.osCondition.map { Formatting.condition($0) },
                ])
            })
    }

    private func storageTable(_ rows: [StorageMeasurement]) -> some View {
        RecordTable(
            title: "SSD", columns: [String(localized: "쓴 양"), String(localized: "사용률")],
            rows: rows.map { row in
                RecordTable.Row(id: row.id, at: row.measuredAt, values: [
                    Formatting.bytes(row.reading.bytesWritten), Formatting.percent(Double(row.reading.percentageUsed)),
                ])
            })
    }
}

private struct HistoryChart: View {
    let metric: ChartMetric
    let points: [HistoryContent.Point]
    let changes: [Date]

    var body: some View {
        if let first = points.first, let last = points.last,
           let lowest = points.min(by: { $0.value < $1.value }), let highest = points.max(by: { $0.value < $1.value }) {
            // The time of a change is that of a record, which may lack this value.
            let times = min(first.at, changes.first ?? first.at)...max(last.at, changes.last ?? last.at)
            ChartRow(
                metric: metric,
                summary: Formatting.summary(latest: text(last), lowest: text(lowest), highest: text(highest)),
                note: points.contains(where: \.isEstimated) ? String(localized: "빈 원은 추정값입니다.") : nil,
                labels: changes.isEmpty ? nil : changes
                    .map { String(localized: "배터리 변경 감지 \(Formatting.recordedAt($0))") }.joined(separator: ", "),
                values: lowest.value...highest.value, times: times, timeMarks: .automatic(desiredCount: 4)
            ) {
                ForEach(changes, id: \.self) { date in
                    RuleMark(x: .value("시각", date))
                        .foregroundStyle(Color.secondary)
                        .lineStyle(StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                        .annotation(
                            position: .top, spacing: 2,
                            overflowResolution: .init(x: .fit(to: .chart), y: .disabled)
                        ) {
                            Text("배터리 변경 감지").font(.caption).foregroundStyle(.secondary)
                        }
                }
                ForEach(points, id: \.at) { point in
                    if let line = point.line {
                        LineMark(
                            x: .value("시각", point.at), y: .value(metric.title, point.value),
                            series: .value("선", line))
                    }
                    if point.isEstimated {
                        PointMark(x: .value("시각", point.at), y: .value(metric.title, point.value))
                            .symbol(.circle.strokeBorder(lineWidth: 1.5))
                    } else if point.isAlone {
                        PointMark(x: .value("시각", point.at), y: .value(metric.title, point.value))
                    }
                }
            }
        }
    }

    private func text(_ point: HistoryContent.Point) -> String {
        metric.text(point.value, isEstimated: point.isEstimated)
    }
}

/// Records with the time in the first column. A value that a record lacks is left blank.
private struct RecordTable: View {
    struct Row: Identifiable {
        let id: UUID
        let at: Date
        let values: [String?]
    }

    let title: LocalizedStringKey
    let columns: [String]
    let rows: [Row]
    /// A form builds all its rows at once, which takes seconds for the records of some years.
    @State private var limit = 50

    var body: some View {
        Section(title) {
            line(String(localized: "시각"), columns)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)   // every row names its values
            ForEach(rows.prefix(limit)) { row in
                line(Formatting.recordedAt(row.at), row.values)
                    .monospacedDigit()
                    .accessibilityElement(children: .ignore)
                    .accessibilityAddTraits(.isStaticText)
                    .accessibilityLabel(Formatting.recordedAt(row.at))
                    .accessibilityValue(
                        zip(columns, row.values).compactMap { title, value in value.map { "\(title) \($0)" } }
                            .joined(separator: ", "))
            }
            if rows.count > limit { Button("이전 기록 더 보기") { limit += 200 } }
        }
    }

    private func line(_ time: String, _ values: [String?]) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            // On one line if there is room; date and time below each other in the smallest window.
            Text(time).frame(minWidth: 85, maxWidth: 165, alignment: .leading).layoutPriority(1)
            ForEach(values.indices, id: \.self) {
                Text(values[$0] ?? "").frame(minWidth: 58, maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}
