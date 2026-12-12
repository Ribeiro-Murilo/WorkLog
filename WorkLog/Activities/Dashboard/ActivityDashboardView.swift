import Combine
import SwiftUI

struct ActivityDashboardView: View {
    private enum Pane { case overview, timeline, review }

    @Environment(\.dependencies) private var dependencies
    @State private var model = ActivityDashboardViewModel()
    @State private var pane = Pane.overview
    @State private var period = Calendar.Component.day
    @State private var date: Date?
    @State private var showFilters = false
    @State private var showSettings = false
    @State private var review: ActivityTimelineRow?

    private var monitor: ActivityMonitorService { dependencies.activityMonitor }
    private var interval: DateInterval {
        Calendar.current.dateInterval(of: period, for: date ?? .now) ?? DateInterval()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            controls
            Divider()
            if let message = monitor.lastError {
                Label(message, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange).padding(12)
            }
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Atividades")
        .navigationSubtitle(monitor.isPaused ? "Monitoramento em pausa" : "Monitoramento · \(monitor.mode.title)")
        .toolbar {
            ToolbarItemGroup {
                if monitor.mode != .disabled {
                    if monitor.isPaused {
                        Button("Retomar monitoramento", systemImage: "play") { monitor.resume() }
                    } else {
                        Menu("Pausar monitoramento", systemImage: "pause") {
                            Button("Por 15 minutos") { monitor.pause(for: 15 * 60) }
                            Button("Por 1 hora") { monitor.pause(for: 60 * 60) }
                            Button("Por 4 horas") { monitor.pause(for: 4 * 60 * 60) }
                        }
                    }
                }
                Button("Configurar monitoramento", systemImage: "gearshape") { showSettings = true }
            }
        }
        .onChange(of: interval, initial: true) { reload() }
        .onChange(of: [monitor.revision, monitor.historyRevision]) { reload(refreshSessions: false) }
        .onChange(of: dependencies.sessionRepository.dataRevision) { reload() }
        .onChange(of: dependencies.folderSyncService.dataRevision) { reload() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            if date == nil { reload() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemClockDidChange)) { _ in reload() }
        .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in reload() }
        .sheet(isPresented: $showSettings) {
            VStack(spacing: 0) {
                HStack {
                    Text("Monitoramento de atividades").font(.headline)
                    Spacer()
                    Button("Cancelar") { showSettings = false }.keyboardShortcut(.cancelAction)
                }.padding()
                Divider()
                ActivitySettingsView(onApply: { showSettings = false }).frame(width: 620, height: 540)
            }
            .environment(\.dependencies, dependencies)
        }
        .sheet(item: $review, onDismiss: { reload() }) { row in
            ActivityReviewView(row: row, projects: model.projects)
                .environment(\.dependencies, dependencies)
        }
    }

    private func reload(refreshSessions: Bool = true) {
        model.reload(in: interval, using: dependencies, refreshSessions: refreshSessions)
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("Período", selection: $period) {
                    Text("Dia").tag(Calendar.Component.day)
                    Text("Semana").tag(Calendar.Component.weekOfYear)
                    Text("Mês").tag(Calendar.Component.month)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                DatePicker("Data de referência", selection: Binding(
                    get: { date ?? .now },
                    set: { date = Calendar.current.isDateInToday($0) ? nil : $0 }
                ), in: ...Date.now, displayedComponents: .date)
                .labelsHidden()
                Button("Hoje") { date = nil }.disabled(date == nil)
                Spacer()
                Button("Filtros", systemImage: model.filter == .init()
                       ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") {
                    showFilters.toggle()
                }
                .popover(isPresented: $showFilters) {
                    ActivityFilterView(model: model).frame(width: 370).padding()
                }
            }
            .controlSize(.small)
            HStack {
                Picker("Visualização", selection: $pane) {
                    Text("Visão geral").tag(Pane.overview)
                    Text("Linha do tempo").tag(Pane.timeline)
                    Text("Revisar (\(model.report.reviewRows.count))").tag(Pane.review)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                Spacer()
                if period != .day {
                    let end = interval.end.addingTimeInterval(-1)
                    Text(interval.start..<end, format: .interval.day().month(.abbreviated))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .padding(16)
    }

    @ViewBuilder
    private var content: some View {
        if let message = model.loadError {
            ContentUnavailableView {
                Label("Erro ao carregar atividades", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Tentar novamente") { reload() }
            }
        } else if model.report.rows.isEmpty {
            emptyState
        } else if pane == .overview {
            ActivityOverviewView(report: model.report) { pane = .review }
        } else if pane == .review && model.report.reviewRows.isEmpty {
            ContentUnavailableView("Nenhum período para revisar", systemImage: "checkmark.circle",
                                   description: Text("Não há lacunas ou divergências nesta seleção."))
        } else {
            ActivityTimelineView(rows: pane == .review ? model.report.reviewRows : model.report.rows,
                                 projectNames: model.projectNames, showDay: period != .day) { review = $0 }
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        if model.filter != .init() {
            ContentUnavailableView {
                Label("Nenhuma atividade com esses filtros", systemImage: "line.3.horizontal.decrease.circle")
            } actions: {
                Button("Limpar filtros") { model.filter = .init() }
            }
        } else if monitor.mode == .disabled {
            ContentUnavailableView {
                Label("Monitoramento desativado", systemImage: "macwindow")
            } description: {
                Text("Acompanhe o tempo em primeiro plano neste Mac. Escolha Observador para ver estatísticas ou Assistente para receber sugestões de apontamento.")
            } actions: {
                Button("Configurar monitoramento…") { showSettings = true }.buttonStyle(.borderedProminent)
            }
        } else {
            ContentUnavailableView("Nenhuma atividade no período", systemImage: "calendar",
                                   description: Text("Ajuste a data ou aguarde o registro da próxima atividade."))
        }
    }
}

private struct ActivityFilterView: View {
    @Bindable var model: ActivityDashboardViewModel

    var body: some View {
        Form {
            Picker("Aplicativo", selection: $model.filter.bundleID) {
                Text("Todos").tag(String?.none)
                ForEach(model.applications, id: \.id) { app in Text(app.name).tag(Optional(app.id)) }
                if let id = model.filter.bundleID, !model.applications.contains(where: { $0.id == id }) {
                    Text(id).tag(Optional(id))
                }
            }
            Picker("Projeto identificado", selection: $model.filter.projectID) {
                Text("Todos").tag(UUID?.none)
                ForEach(model.projects) { project in Text(project.name).tag(Optional(project.id)) }
                if let id = model.filter.projectID, model.projectNames[id] == nil {
                    Text("Indisponível").tag(Optional(id))
                }
            }
            Picker("Categoria", selection: $model.filter.category) {
                Text("Todas").tag(ActivityCategory?.none)
                ForEach(ActivityCategory.allCases) { category in Text(category.title).tag(Optional(category)) }
            }
            Picker("Classificação", selection: $model.filter.rating) {
                Text("Todas").tag(ActivityRating?.none)
                ForEach(ActivityRating.allCases.filter { $0 != .ignored }) { item in Text(item.title).tag(Optional(item)) }
            }
            Button("Limpar filtros") { model.filter = .init() }.disabled(model.filter == .init())
        }
    }
}
