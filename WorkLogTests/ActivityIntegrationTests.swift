import Foundation
import SwiftData
import Testing
@testable import WorkLog

@MainActor
struct ActivityIntegrationTests {
    private let code = ActivityContext(bundleID: "com.microsoft.VSCode", appName: "Code",
                                       documentPath: "/work/WorkLog/App.swift")

    @Test func optInPauseClearAndDisableNeverCreateSessions() throws {
        let dependencies = DependencyContainer(modelContext: makeInMemoryContext())
        let monitor = dependencies.activityMonitor
        let start = Date.now.addingTimeInterval(-60)
        let interval = DateInterval(start: start, duration: 120)
        monitor.process(code, at: start)
        monitor.process(nil, at: start.addingTimeInterval(3))
        #expect(try monitor.records(in: interval).isEmpty)
        var settings = ActivityPreferences()
        settings.mode = .observer
        try monitor.configure(settings)
        monitor.process(code, at: start.addingTimeInterval(5))
        for offset in stride(from: 10, through: 50, by: 5) {
            monitor.process(code, at: start.addingTimeInterval(Double(offset)))
        }
        let rows = try monitor.records(in: interval)
        #expect(rows.count == 1)
        #expect(rows.first?.start == start.addingTimeInterval(5))
        #expect(rows.first?.end == start.addingTimeInterval(50))
        #expect(rows.first?.userName.isEmpty == false)
        #expect(rows.first?.computerName.isEmpty == false)
        monitor.pause(for: 600)
        #expect(monitor.isPaused)
        try monitor.clearHistory()
        monitor.process(code, at: .now)
        monitor.process(nil, at: Date.now.addingTimeInterval(1))
        #expect(try monitor.records(in: interval).isEmpty)
        monitor.resume()
        #expect(!monitor.isPaused)
        settings.mode = .disabled
        try monitor.configure(settings)
        monitor.process(code, at: .now)
        monitor.process(nil, at: Date.now.addingTimeInterval(1))
        #expect(try monitor.records(in: interval).isEmpty)
        #expect(try dependencies.sessionRepository.fetchAll(for: nil).isEmpty)
    }

    @Test func onlyUserConfirmationStartsTimerAndManualChangeInvalidatesOldPrompt() throws {
        let dependencies = DependencyContainer(modelContext: makeInMemoryContext())
        let monitor = dependencies.activityMonitor
        let project = Project(name: "WorkLog", client: "A", dailyRate: 100, category: .work)
        try dependencies.projectRepository.insert(project)
        try monitor.setIdentifiers(ProjectIdentifiers(directories: ["/work/WorkLog"]), for: project.id)
        var settings = ActivityPreferences()
        settings.mode = .assistant
        settings.readWindows = true
        settings.startSeconds = 5
        try monitor.configure(settings)
        let start = Date.now.addingTimeInterval(-7)
        monitor.process(code, at: start)
        monitor.process(code, at: start.addingTimeInterval(6))
        let alert = try #require(monitor.suggestion)
        #expect(!dependencies.timerService.isRunning)
        try monitor.accept(alert, retroactive: true)
        #expect(dependencies.timerService.activeSession?.startTime == start)
        #expect(dependencies.timerService.activeProject?.id == project.id)
        #expect(throws: (any Error).self) { try monitor.accept(alert, retroactive: true) }
        try dependencies.timerService.stop()
        #expect(try dependencies.sessionRepository.fetchAll(for: nil).count == 1)
    }

    @Test func staleAndArchivedProjectsCannotBeStartedFromTheNotch() throws {
        let dependencies = DependencyContainer(modelContext: makeInMemoryContext())
        let monitor = dependencies.activityMonitor
        let project = Project(name: "WorkLog", client: "A", dailyRate: 0, category: .work)
        try dependencies.projectRepository.insert(project)
        try monitor.setIdentifiers(ProjectIdentifiers(directories: ["/work/WorkLog"]), for: project.id)
        var settings = ActivityPreferences()
        settings.mode = .assistant
        settings.readWindows = true
        settings.startSeconds = 5
        try monitor.configure(settings)
        let start = Date.now.addingTimeInterval(-12)
        monitor.process(code, at: start)
        monitor.process(code, at: start.addingTimeInterval(6))
        let alert = try #require(monitor.suggestion)
        try dependencies.projectRepository.archive(project, archived: true)
        #expect(throws: (any Error).self) { try monitor.accept(alert, retroactive: false) }
        monitor.process(code, at: .now)
        #expect(monitor.suggestion == nil)
        #expect(!dependencies.timerService.isRunning)
        #expect(try dependencies.sessionRepository.fetchAll(for: nil).isEmpty)
    }

    @Test func outOfOrderSamplesDoNotBackdateAnAssistantPrompt() throws {
        let dependencies = DependencyContainer(modelContext: makeInMemoryContext())
        let monitor = dependencies.activityMonitor
        let project = Project(name: "WorkLog", client: "A", dailyRate: 0, category: .work)
        try dependencies.projectRepository.insert(project)
        try monitor.setIdentifiers(ProjectIdentifiers(directories: ["/work/WorkLog"]), for: project.id)
        var settings = ActivityPreferences()
        settings.mode = .assistant
        settings.readWindows = true
        settings.startSeconds = 5
        try monitor.configure(settings)
        let last = Date.now.addingTimeInterval(-7)
        monitor.process(nil, at: last)
        monitor.process(code, at: last.addingTimeInterval(-10))
        monitor.process(code, at: last.addingTimeInterval(1))
        #expect(monitor.suggestion == nil)
        monitor.process(code, at: last.addingTimeInterval(6))
        #expect(monitor.suggestion?.since == last.addingTimeInterval(1))
    }

    @Test func windowMetadataOnlySuppliesRepositoryForAnExactProviderHost() {
        let browser = ActivityContext(bundleID: "com.apple.Safari", appName: "Safari")
        let detected = WindowContextService.context(browser, title: "Teste",
            document: "https://github.com/owner/WorkLog/pull/1?secret=token#fragment")
        #expect(detected.domain == "github.com")
        #expect(detected.repository == "owner/WorkLog")
        #expect(detected.documentPath == nil)
        let unrelated = WindowContextService.context(browser, title: nil,
            document: "https://github.com.example.org/owner/WorkLog")
        #expect(unrelated.repository == nil)
        let local = WindowContextService.context(code, title: nil, document: "file:///work/WorkLog/Primeiro%20dia.swift")
        #expect(local.documentPath == "/work/WorkLog/Primeiro dia.swift")
        #expect(local.domain == nil)
    }

    @Test func archivedLinksNeitherAuthorizeSitesNorCompeteWithActiveProjects() throws {
        let dependencies = DependencyContainer(modelContext: makeInMemoryContext())
        let monitor = dependencies.activityMonitor
        let old = Project(name: "Arquivado", client: "A", dailyRate: 0, category: .work, isArchived: true)
        let active = Project(name: "Ativo", client: "A", dailyRate: 0, category: .work)
        try dependencies.projectRepository.insert(old)
        try dependencies.projectRepository.insert(active)
        try monitor.setIdentifiers(ProjectIdentifiers(domains: ["work.example", "old.example"]), for: old.id)
        try monitor.setIdentifiers(ProjectIdentifiers(domains: ["work.example"]), for: active.id)
        var settings = ActivityPreferences()
        settings.mode = .observer
        settings.readWindows = true
        try monitor.configure(settings)
        let start = Date.now.addingTimeInterval(-12)
        var browser = ActivityContext(bundleID: "com.apple.Safari", appName: "Safari", domain: "work.example")
        monitor.process(browser, at: start)
        browser.domain = "old.example"
        monitor.process(browser, at: start.addingTimeInterval(5))
        monitor.process(nil, at: start.addingTimeInterval(10))
        let rows = try monitor.records(in: DateInterval(start: start, duration: 12))
        #expect(rows.count == 2)
        #expect(rows.first?.projectID == active.id)
        #expect(rows.last?.domain == nil)
    }

    @Test func resumeCannotActOnADifferentPausedSessionAfterExternalChanges() throws {
        let dependencies = DependencyContainer(modelContext: makeInMemoryContext())
        let monitor = dependencies.activityMonitor
        let project = Project(name: "WorkLog", client: "A", dailyRate: 0, category: .work)
        try dependencies.projectRepository.insert(project)
        try monitor.setIdentifiers(ProjectIdentifiers(directories: ["/work/WorkLog"]), for: project.id)
        var settings = ActivityPreferences()
        settings.mode = .assistant
        settings.readWindows = true
        settings.startSeconds = 5
        try monitor.configure(settings)
        let now = Date.now
        func paused(_ seconds: TimeInterval) -> Session {
            let start = now.addingTimeInterval(-seconds)
            return Session(project: project, date: start, startTime: start, endTime: start.addingTimeInterval(15),
                           durationSeconds: 15, category: .work, status: .paused)
        }
        try dependencies.sessionRepository.insert(paused(120))
        monitor.process(code, at: now.addingTimeInterval(-7))
        monitor.process(code, at: now.addingTimeInterval(-1))
        let prompt = try #require(monitor.suggestion)
        #expect(prompt.kind == .resume)
        // A importação grava no contexto sem passar pelo SessionRepository.
        let replacement = paused(60)
        dependencies.modelContext.insert(replacement)
        try dependencies.modelContext.save()
        #expect(throws: ActivityReconciliationError.sessionChanged) {
            try monitor.accept(prompt, retroactive: false)
        }
        #expect(replacement.status == .paused)
        #expect(!dependencies.timerService.isRunning)
    }

    @Test func disableStopsCollectionEvenWhenAnotherEditIsInvalid() throws {
        let dependencies = DependencyContainer(modelContext: makeInMemoryContext())
        let monitor = dependencies.activityMonitor
        var draft = ActivityPreferences()
        draft.mode = .observer
        try monitor.configure(draft)
        draft.mode = .disabled
        draft.privateDomains = ["https://private.example/"]
        #expect(throws: ActivityPreferences.InvalidSettings.self) { try monitor.configure(draft) }
        #expect(monitor.mode == .disabled)
    }

    @Test func unavailableLocalStoreDoesNotReportSuccessfulErasure() throws {
        let dependencies = DependencyContainer(modelContext: makeInMemoryContext())
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        try Data("store unavailable".utf8).write(to: file)
        let monitor = ActivityMonitorService(directory: file, timer: dependencies.timerService,
            projects: dependencies.projectRepository, sessions: dependencies.sessionRepository)
        #expect(monitor.lastError != nil)
        #expect(throws: (any Error).self) { try monitor.clearHistory() }
        #expect(throws: (any Error).self) { try monitor.records(in: DateInterval(start: .now, duration: 5)) }
    }

    @Test func reviewDetectsExistingInvoicesForBothClientsAndRespectsCurrencyAndBoundaries() throws {
        let dependencies = DependencyContainer(modelContext: makeInMemoryContext())
        let a = Project(name: "Suporte", client: "A", dailyRate: 0, currency: .usd, category: .work)
        let b = Project(name: "Suporte", client: "B", dailyRate: 0, category: .work)
        try dependencies.projectRepository.insert(a)
        try dependencies.projectRepository.insert(b)
        let start = Date.now.addingTimeInterval(-600)
        let end = start.addingTimeInterval(60)
        let record = ActivityRecord(start: start, end: end, bundleID: "app", appName: "App", projectID: b.id)
        let log = Session(project: a, date: start, startTime: start, endTime: end,
                          durationSeconds: 60, category: .work, status: .completed)
        let range = DateInterval(start: start, end: end)
        let report = ActivityReport(records: [record], interval: range, logs: ActivityLogSpan.spans(for: [log]))
        let row = try #require(report.reviewRows.first)
        func warning() throws -> Bool {
            try row.overlapsInvoice(targetID: b.id, selection: range,
                projects: dependencies.projectRepository, invoices: dependencies.invoiceRepository)
        }
        func issue(_ number: Int, _ client: String, _ currency: ProjectCurrency, beginning: Date) throws {
            let invoice = Invoice(number: number, client: client, periodStart: beginning,
                                  periodEnd: beginning.addingTimeInterval(90), lineItems: [], currency: currency)
            try dependencies.invoiceRepository.insert(invoice)
        }
        try issue(1, "A", .brl, beginning: start)
        try issue(2, "B", .brl, beginning: end)
        #expect(try !warning())
        try issue(3, "A", .usd, beginning: start)
        #expect(try warning())
        let sourceInvoice = try #require(dependencies.invoiceRepository.fetchAll().first { $0.number == 3 })
        try dependencies.invoiceRepository.delete(sourceInvoice)
        try issue(4, "B", .brl, beginning: start)
        #expect(try warning())
    }
}
