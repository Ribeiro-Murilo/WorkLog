import SwiftUI

struct ActivityTimelineView: View {
    let rows: [ActivityTimelineRow]
    let projectNames: [UUID: String]
    let showDay: Bool
    let review: (ActivityTimelineRow) -> Void

    var body: some View {
        List(rows) { row in
            if row.canReview {
                Button { review(row) } label: { entry(row) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Revisar apontamento")
            } else {
                entry(row)
            }
        }
        .listStyle(.inset)
    }

    private func entry(_ row: ActivityTimelineRow) -> some View {
        let app = [row.record.appName, row.record.domain].compactMap { $0 }.joined(separator: " · ")
        let detected = row.record.projectID.flatMap { projectNames[$0] }
        let logged = row.source?.projectID.flatMap { projectNames[$0] }
        let clock = Date.FormatStyle.dateTime.hour().minute().second()
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("\(row.interval.start, format: clock) – \(row.interval.end, format: clock)").monospacedDigit()
                HStack(spacing: 5) {
                    if showDay { Text(row.interval.start, format: .dateTime.day().month(.abbreviated)) }
                    Text(row.interval.duration.activityDuration).monospacedDigit()
                }.font(.caption).foregroundStyle(.secondary)
            }
            .frame(minWidth: 135, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle().fill(row.record.rating.tint).frame(width: 7, height: 7)
                    Text(app).fontWeight(.medium)
                }
                Text(detected ?? "Projeto não identificado")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .trailing, spacing: 3) {
                statusLabel(row.status)
                if let logged, row.status != .matching {
                    Text("Em \(logged)").font(.caption).foregroundStyle(.secondary)
                }
            }
            .frame(width: 155, alignment: .trailing)
            Image(systemName: "chevron.right")
                .font(.caption.bold()).foregroundStyle(.tertiary)
                .opacity(row.canReview ? 1 : 0).accessibilityHidden(true)
        }
        .lineLimit(1)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
        .help([app, row.record.category.title, row.record.rating.title,
               "\(row.record.userName) · \(row.record.computerName)"].joined(separator: "\n"))
    }

    @ViewBuilder
    private func statusLabel(_ status: ActivityTimelineRow.Status) -> some View {
        switch status {
        case .matching: Label("Correto", systemImage: "checkmark.circle").foregroundStyle(.green)
        case .recorded: Label("Registrado", systemImage: "clock")
        case .missing: Label("Sem apontamento", systemImage: "plus.circle").foregroundStyle(Color.accentColor)
        case .divergent: Label("Projeto divergente", systemImage: "arrow.left.arrow.right").foregroundStyle(.orange)
        case .conflict: Label("Sobreposição", systemImage: "exclamationmark.triangle").foregroundStyle(.red)
        }
    }
}

struct ActivityReviewView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dependencies) private var dependencies
    let row: ActivityTimelineRow
    let projects: [ActivityDashboardViewModel.ProjectOption]
    @State private var targetID: UUID?
    @State private var start: Date
    @State private var end: Date
    @State private var message: String?
    @State private var confirmInvoiced = false

    init(row: ActivityTimelineRow, projects: [ActivityDashboardViewModel.ProjectOption]) {
        self.row = row
        self.projects = projects
        _start = State(initialValue: row.interval.start)
        _end = State(initialValue: row.interval.end)
        _targetID = State(initialValue: projects.first { !$0.archived && $0.id == row.record.projectID }?.id)
    }

    private var targets: [ActivityDashboardViewModel.ProjectOption] {
        projects.filter { !$0.archived && $0.id != row.source?.projectID }
    }

    private var withinActivity: Bool {
        start >= row.interval.start && end <= row.interval.end
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(row.source == nil ? "Criar sessão manual" : "Revisar projeto divergente")
                .font(.title2.bold())
            Text([row.record.appName, row.record.domain, row.record.rating.title].compactMap { $0 }.joined(separator: " · "))
                .foregroundStyle(.secondary)
            Form {
                if let source = row.source {
                    LabeledContent("Registrado em", value: projects.first { $0.id == source.projectID }?.name ?? "Indisponível")
                }
                Picker("Projeto de destino", selection: $targetID) {
                    Text("Selecione um projeto").tag(UUID?.none)
                    ForEach(targets) { project in Text(project.name).tag(Optional(project.id)) }
                }
                CycleDateField("Início", selection: $start)
                CycleDateField("Fim", selection: $end)
                LabeledContent("Duração", value: end.timeIntervalSince(start).activityDuration)
                    .monospacedDigit()
            }
            if targets.isEmpty {
                Text("Cadastre ou desarquive um projeto de destino para continuar.").foregroundStyle(.orange)
            } else if !withinActivity || end <= start {
                Text("Escolha horários dentro da atividade, com o fim posterior ao início.").foregroundStyle(.red)
                Button("Restaurar horários") {
                    start = row.interval.start
                    end = row.interval.end
                }
            } else {
                Text(row.source == nil
                     ? "Confirme somente o período em que trabalhou. A nova sessão entra nos relatórios e nas estimativas de faturamento."
                     : "Apenas o período selecionado muda de projeto. O tempo total é preservado e as estimativas de faturamento podem mudar.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let message { Text(message).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("Cancelar") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(row.source == nil ? "Criar sessão" : "Transferir período") { confirm() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!withinActivity || end <= start || !targets.contains { $0.id == targetID })
            }
        }
        .padding(22)
        .frame(width: 465)
        .alert("Já existe uma fatura neste período", isPresented: $confirmInvoiced) {
            Button("Cancelar", role: .cancel) {}
            Button("Confirmar ajuste") { confirm(acknowledgedInvoice: true) }
        } message: {
            Text("O ajuste não altera as faturas emitidas. Confira se o tempo já foi cobrado antes de incluí-lo em outra fatura.")
        }
    }

    private func confirm(acknowledgedInvoice: Bool = false) {
        guard let targetID, start < end else { return }
        do {
            let interval = DateInterval(start: start, end: end)
            guard try dependencies.activityMonitor.records(in: interval).contains(where: {
                $0.id == row.record.id && $0.start <= start && $0.end >= end
            }) else {
                message = "O período não está mais no histórico de atividades. Feche a revisão e confira a linha do tempo."
                return
            }
            if !acknowledgedInvoice,
               try row.overlapsInvoice(targetID: targetID, selection: interval, projects: dependencies.projectRepository,
                                       invoices: dependencies.invoiceRepository) {
                confirmInvoiced = true
                return
            }
            try row.confirm(targetID: targetID, selection: interval, projects: dependencies.projectRepository,
                            sessions: dependencies.sessionRepository, timer: dependencies.timerService)
            dismiss()
        } catch {
            message = error.localizedDescription
        }
    }
}
