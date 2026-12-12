import Charts
import SwiftUI

extension TimeInterval {
    var activityDuration: String {
        self > 0 && self < 1 ? "< 1 s" : formattedClock(showSeconds: true)
    }
}

struct ActivityOverviewView: View {
    let report: ActivityReport
    let review: () -> Void

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 16) {
                metrics
                if !report.reviewRows.isEmpty {
                    HStack {
                        if report.divergent > 0 {
                            Label("\(report.divergent.activityDuration) em projeto divergente",
                                  systemImage: "arrow.left.arrow.right").monospacedDigit()
                        } else {
                            Label("Períodos sem apontamento", systemImage: "timer")
                        }
                        Spacer()
                        Button("Revisar apontamentos", action: review)
                    }
                }
                Text("Tempo por categoria").font(.headline)
                distribution
                Divider()
                Text("Uso por aplicativo").font(.headline)
                ForEach(report.applications) { app in
                    applicationRow(app)
                }
            }
            .padding(20)
        }
    }

    private var metrics: some View {
        let percent = report.productivity?.formatted(.percent.precision(.fractionLength(1))) ?? "—"
        return LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 3), spacing: 12) {
            SummaryCardView(title: "Tempo monitorado", value: report.monitored.activityDuration, symbolName: "clock")
            SummaryCardView(title: "Produtividade", value: percent, symbolName: "chart.pie")
                .help("Tempo produtivo dividido pela soma dos tempos produtivo, neutro e improdutivo.")
            SummaryCardView(title: "Sem apontamento", value: report.missing.activityDuration, symbolName: "timer")
                .help("Tempo monitorado fora dos ciclos de trabalho. Pode incluir atividades pessoais.")
            SummaryCardView(title: "Produtivo", value: report.productive.activityDuration, symbolName: "arrow.up.right")
            SummaryCardView(title: "Neutro", value: report.neutral.activityDuration, symbolName: "minus")
            SummaryCardView(title: "Improdutivo", value: report.unproductive.activityDuration, symbolName: "arrow.down.right")
        }
    }

    private var distribution: some View {
        Chart(report.categories) { category in
            BarMark(x: .value("Segundos", category.duration),
                    y: .value("Categoria", category.id.title), height: .fixed(12))
                .cornerRadius(4)
                .foregroundStyle(Color.accentColor)
                .annotation(position: .leading, spacing: 10) {
                    Text(category.id.title).font(.callout).foregroundStyle(.secondary)
                }
                .annotation(position: .trailing, spacing: 8) {
                    Text(category.duration.activityDuration).font(.callout).monospacedDigit()
                }
                .accessibilityLabel(category.id.title)
                .accessibilityValue(category.duration.activityDuration)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartXScale(domain: 0...(report.categories.first?.duration ?? 1),
                     range: .plotDimension(startPadding: 134, endPadding: 78))
        .frame(height: CGFloat(report.categories.count) * 28 + 6)
    }

    private func applicationRow(_ app: ActivityReport.Application) -> some View {
        HStack(spacing: 8) {
            Image(systemName: app.id.category.symbol)
                .frame(width: 18).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.id.name).fontWeight(.medium)
                if let domain = app.domain { Text(domain).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .help([app.id.name, app.domain].compactMap { $0 }.joined(separator: " · "))
            Text(app.id.category.title).foregroundStyle(.secondary).frame(width: 124, alignment: .leading)
            HStack(spacing: 6) {
                Circle().fill(app.id.rating.tint).frame(width: 7, height: 7)
                Text(app.id.rating.title)
            }
            .frame(width: 116, alignment: .leading)
            Text(app.duration.activityDuration).monospacedDigit().frame(width: 70, alignment: .trailing)
        }
        .lineLimit(1)
    }
}
