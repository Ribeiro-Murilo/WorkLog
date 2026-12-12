import Foundation
import Observation

/// Só a atividade mais recente pode crescer entre checkpoints. Uma limpeza,
/// mudança de retenção, troca de período ou recuo do relógio invalida a consulta.
struct ActivityRecordCache {
    private(set) var records: [ActivityRecord] = []
    private(set) var interval: DateInterval?
    private var historyRevision: Int?
    private var lastRead = Date.distantPast
    private var newestStart: Date?

    mutating func update(in interval: DateInterval, historyRevision: Int, now: Date = .now,
                         fetch: (DateInterval) throws -> [ActivityRecord]) rethrows {
        let incremental = self.interval == interval && self.historyRevision == historyRevision && lastRead <= now
        let cursor = min(newestStart ?? interval.start, lastRead)
        let from = incremental ? max(cursor, interval.start) : interval.start
        let samples = try fetch(DateInterval(start: from, end: interval.end))
        var ids = Set<UUID>()
        // O registro vivo substitui o checkpoint do mesmo id, inclusive ao pausar a coleta.
        let incoming = samples.reversed().filter { ids.insert($0.id).inserted }.reversed()
        if from == interval.start {
            records.removeAll(keepingCapacity: true)
        } else {
            records.removeAll { $0.end > from || ids.contains($0.id) }
        }
        records.append(contentsOf: incoming)
        newestStart = incoming.map(\.start).max()
        self.interval = interval
        self.historyRevision = historyRevision
        lastRead = now
    }
}

@MainActor
@Observable
final class ActivityDashboardViewModel {
    struct ProjectOption: Identifiable {
        let id: UUID
        let name: String
        let archived: Bool
    }

    var filter = ActivityDashboardFilter() {
        didSet { updateReport() }
    }
    private(set) var report = ActivityReport(records: [], interval: DateInterval())
    private(set) var projects: [ProjectOption] = []
    private(set) var projectNames: [UUID: String] = [:]
    private(set) var applications: [(id: String, name: String)] = []
    private(set) var loadError: String?
    @ObservationIgnored private var cache = ActivityRecordCache()
    @ObservationIgnored private var logs: [ActivityLogSpan] = []

    func reload(in interval: DateInterval, using dependencies: DependencyContainer, refreshSessions: Bool = true) {
        do {
            // Mudanças de janela não exigem consultar novamente todo o histórico de sessões.
            if refreshSessions || interval != cache.interval {
                let sessions = try dependencies.sessionRepository.fetchSessions(in: interval)
                logs = ActivityLogSpan.spans(for: sessions)
                let all = try dependencies.projectRepository.fetchAll(includeArchived: true)
                let grouped = Dictionary(grouping: all, by: \.name)
                projects = all.map { project in
                    let duplicate = (grouped[project.name]?.count ?? 0) > 1
                    let name = duplicate ? "\(project.name) · \(project.client)" : project.name
                    return ProjectOption(id: project.id, name: name, archived: project.isArchived)
                }
                projectNames = Dictionary(projects.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            }
            let monitor = dependencies.activityMonitor
            try cache.update(in: interval, historyRevision: monitor.historyRevision, fetch: monitor.records(in:))
            var apps: [String: String] = [:]
            for sample in cache.records where sample.rating != .ignored {
                apps[sample.bundleID] = sample.appName
            }
            applications = apps.map { (id: $0.key, name: $0.value) }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            loadError = nil
            updateReport()
        } catch {
            loadError = error.localizedDescription
            cache = ActivityRecordCache()
            applications = []
            report = ActivityReport(records: [], interval: interval)
        }
    }

    private func updateReport() {
        guard let interval = cache.interval else { return }
        report = ActivityReport(records: cache.records, interval: interval, logs: logs, filter: filter)
    }
}
