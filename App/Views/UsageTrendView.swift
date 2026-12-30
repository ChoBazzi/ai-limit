import Charts
import SwiftUI
import AILimitCore
import AILimitShared

struct UsageTrendView: View {
    let state: ProviderState
    let history: UsageHistory
    @State private var period: Period = .week

    private enum Period: CaseIterable, Hashable {
        case day, week, month

        var days: Double { switch self { case .day: 1; case .week: 7; case .month: 30 } }
        var label: String {
            switch self {
            case .day: String(localized: "24시간")
            case .week: String(localized: "7일")
            case .month: String(localized: "30일")
            }
        }
        var axisFormat: Date.FormatStyle { self == .day ? .dateTime.hour() : .dateTime.month(.defaultDigits).day() }
    }

    private struct Segment: Identifiable {
        let id: String
        let samples: ArraySlice<UsageHistorySample>
    }

    private struct Series: Identifiable {
        let id: String
        let title: String
        let color: Color
        let stroke: StrokeStyle
        let segments: [Segment]
        let latest: Double
        let lowest: Double
    }

    var body: some View {
        let now = Date()
        let range = now.addingTimeInterval(-period.days * 24 * 60 * 60)...now
        let series = series(in: range)
        VStack(alignment: .leading, spacing: 12) {
            Text("잔여 한도 추이").font(.headline).accessibilityAddTraits(.isHeader)
            Picker("조회 기간", selection: $period) {
                ForEach(Period.allCases, id: \.self) { period in Text(period.label).tag(period) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(maxWidth: 260)

            if series.contains(where: { $0.segments.count > 1 || ($0.segments.first?.samples.count ?? 0) > 1 }) {
                chart(series, in: range)
                legend(series)
            } else {
                Text("이 기간의 기록이 아직 부족합니다. 사용량을 두 번 이상 기록하면 추이를 볼 수 있습니다.")
                    .font(.callout)
                    .foregroundStyle(.subdued)
                    .accessibilityValue(Text(verbatim: series.map { "\($0.title): \(summary($0))" }.joined(separator: ". ")))
            }
            Text("이 Mac에서 앱이 실행되는 동안 확인한 값입니다.")
                .font(.subheadline)
                .foregroundStyle(.subdued)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func chart(_ series: [Series], in range: ClosedRange<Date>) -> some View {
        Chart {
            ForEach(series) { limit in
                ForEach(limit.segments) { segment in
                    if segment.samples.count == 1, let point = segment.samples.first {
                        PointMark(x: .value(String(localized: "관측 시각"), point.date), y: .value(String(localized: "잔여 한도"), remaining(point)))
                            .foregroundStyle(limit.color)
                            .symbolSize(22)
                    } else {
                        ForEach(segment.samples, id: \.date) { point in
                            LineMark(
                                x: .value(String(localized: "관측 시각"), point.date),
                                y: .value(String(localized: "잔여 한도"), remaining(point)),
                                series: .value(String(localized: "관측 구간"), segment.id)
                            )
                            .foregroundStyle(limit.color)
                            .lineStyle(limit.stroke)
                            .interpolationMethod(.stepEnd)
                        }
                    }
                }
            }
        }
        .chartXScale(domain: range)
        .chartYScale(domain: 0...100)
        .chartXAxis {
            AxisMarks(values: .automatic(desiredCount: 5)) {
                AxisGridLine()
                AxisValueLabel(format: period.axisFormat)
            }
        }
        .chartYAxis {
            AxisMarks(position: .leading, values: [0.0, 25, 50, 75, 100]) { value in
                AxisGridLine()
                AxisValueLabel {
                    if let percent = value.as(Double.self) { Text("\(Int(percent))%") }
                }
            }
        }
        .frame(height: 154)
        .accessibilityHidden(true)
    }

    private func legend(_ series: [Series]) -> some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 148), spacing: 12, alignment: .leading)], alignment: .leading, spacing: 6) {
            ForEach(series) { limit in
                HStack(spacing: 7) {
                    Path { path in
                        path.move(to: CGPoint(x: 1, y: 4))
                        path.addLine(to: CGPoint(x: 25, y: 4))
                    }
                    .stroke(limit.color, style: limit.stroke)
                    .frame(width: 26, height: 8)
                    Text(limit.title).font(.subheadline)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(limit.title))
                .accessibilityValue(Text(summary(limit)))
            }
        }
    }

    private func series(in range: ClosedRange<Date>) -> [Series] {
        guard let windows = state.lastSuccess?.windows else { return [] }
        let colors: [Color] = [state.provider.accent, .purple, .blue, .orange, .pink]
        return windows.enumerated().compactMap { index, window in
            let samples = history.samples(accountID: state.connectionID, window: window)
            guard let first = samples.firstIndex(where: { $0.date >= range.lowerBound }),
                  let last = samples.lastIndex(where: { $0.date <= range.upperBound }), first <= last else { return nil }
            var segments: [Segment] = []
            var start = first
            var lowest = remaining(samples[first])
            for point in (first + 1)..<(last + 1) {
                // Unchanged values are recorded every 30 minutes, not on each refresh.
                if samples[point].date.timeIntervalSince(samples[point - 1].date) > 90 * 60 {
                    segments.append(Segment(id: "\(window.id)/\(segments.count)", samples: samples[start..<point]))
                    start = point
                }
                lowest = min(lowest, remaining(samples[point]))
            }
            segments.append(Segment(id: "\(window.id)/\(segments.count)", samples: samples[start...last]))
            let dash: [CGFloat] = switch index {
            case 0: []
            case 1: [6, 3]
            case 2: [2, 3]
            default: [CGFloat(2 * index), 3, 2, 3]
            }
            return Series(id: window.id, title: window.title, color: colors[index % colors.count],
                          stroke: StrokeStyle(lineWidth: 2, lineCap: .round, dash: dash),
                          segments: segments, latest: remaining(samples[last]), lowest: lowest)
        }
    }

    private func remaining(_ sample: UsageHistorySample) -> Double { min(100, max(0, 100 - sample.usedPercent)) }

    private func summary(_ limit: Series) -> String {
        let format = FloatingPointFormatStyle<Double>.number.precision(.fractionLength(0...1))
        return String(localized: "최근 \(limit.latest.formatted(format))%, 기간 중 최저 \(limit.lowest.formatted(format))%")
    }
}
