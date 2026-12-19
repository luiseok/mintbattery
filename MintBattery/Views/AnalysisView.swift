import Charts
import History
import Monitoring
import SwiftUI

/// The samples of the battery while the app was running.
struct AnalysisView: View {
    @Bindable var model: AppModel
    let store: HistoryStore
    @State private var query = Query<AnalysisContent>()
    @State private var attempt = 0

    /// A new sample raises the revision once a minute.
    private struct Request: Equatable {
        let period: AnalysisPeriod
        let revision, attempt: Int
    }

    private var request: Request? {
        model.revisionToShow.map { Request(period: model.analysisPeriod, revision: $0, attempt: attempt) }
    }

    var body: some View {
        Form {
            Section {
                Picker("기간", selection: $model.analysisPeriod) {
                    ForEach(AnalysisPeriod.allCases, id: \.self) { Text($0.title) }
                }
                .pickerStyle(.segmented)
                VStack(alignment: .leading, spacing: 2) {
                    Text("앱이 실행 중일 때만 기록됩니다.")
                    Text("선은 평균, 띠는 최소와 최대입니다.")
                }
                .foregroundStyle(.secondary)
            }
            switch query.state {
            case .loading: ProgressView().frame(maxWidth: .infinity)
            case .failed:
                ReadFailure {
                    query.showProgress()
                    attempt += 1
                }
            case .loaded(let content):
                Group {
                    section(.voltage, content.voltage, in: content)
                    section(.current, content.current, in: content, note: String(localized: "0보다 크면 충전, 작으면 방전입니다."))
                    section(.charge, content.charge, in: content)
                }
                .opacity(content.period == model.analysisPeriod ? 1 : 0.5)
            }
        }
        .formStyle(.grouped)
        .task(id: request) {
            guard let request else { return }
            await query.run { [store, identity = model.mac.identity] in
                try AnalysisContent.read(store, identity, period: request.period, now: .now)
            }
        }
    }

    private func section(
        _ metric: ChartMetric, _ series: AnalysisContent.Series, in content: AnalysisContent, note: String? = nil
    ) -> some View {
        Section(metric.title) {
            switch series.state {
            case .empty:
                Text("이 기간에는 기록이 없습니다.").foregroundStyle(.secondary)
            case .single(let point):
                SingleValue(title: metric.title, text: metric.text(point.mean))
            case .chart(let points):
                AnalysisChart(metric: metric, points: points, series: series, content: content, note: note)
            }
        }
    }
}

private struct AnalysisChart: View {
    let metric: ChartMetric
    let points: [ChartPoint]
    let series: AnalysisContent.Series
    let content: AnalysisContent
    let note: String?

    var body: some View {
        if let latest = series.latest, let lowest = points.map(\.min).min(), let highest = points.map(\.max).max() {
            ChartRow(
                metric: metric,
                summary: Formatting.summary(
                    latest: metric.text(latest), lowest: metric.text(lowest), highest: metric.text(highest)),
                note: note, values: lowest...highest, times: content.start...content.end,
                timeMarks: content.period.timeMarks
            ) {
                ForEach(points, id: \.at) { point in
                    AreaMark(
                        x: .value("시각", point.at), yStart: .value("최소", point.min), yEnd: .value("최대", point.max),
                        series: .value("구간", point.segment))
                    .opacity(0.25)
                }
                ForEach(points, id: \.at) { point in
                    LineMark(
                        x: .value("시각", point.at), y: .value("평균", point.mean),
                        series: .value("구간", point.segment))
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                    if series.loneSegments.contains(point.segment) {
                        PointMark(x: .value("시각", point.at), y: .value("평균", point.mean)).symbolSize(8)
                        if point.min < point.max {   // a band needs two points
                            RuleMark(
                                x: .value("시각", point.at), yStart: .value("최소", point.min),
                                yEnd: .value("최대", point.max))
                            .lineStyle(StrokeStyle(lineWidth: 1))
                        }
                    }
                }
            }
        }
    }
}

extension AnalysisPeriod {
    fileprivate var title: LocalizedStringKey {
        switch self {
        case .day: "24시간"
        case .week: "7일"
        case .month: "30일"
        }
    }

    fileprivate var timeMarks: AxisMarkValues {
        switch self {
        case .day: .stride(by: .hour, count: 6)
        case .week: .stride(by: .day, count: 2)
        case .month: .stride(by: .day, count: 7)
        }
    }
}
