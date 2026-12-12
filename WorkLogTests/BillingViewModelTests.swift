import Testing
import Foundation
@testable import WorkLog

@MainActor
struct BillingViewModelTests {
    private func makeSession(project: Project, date: Date, durationSeconds: TimeInterval, status: SessionStatus = .completed) -> Session {
        Session(
            project: project,
            date: date,
            startTime: date,
            endTime: date.addingTimeInterval(durationSeconds),
            durationSeconds: durationSeconds,
            category: .work,
            status: status
        )
    }

    @Test func previewOnlyIncludesSelectedClientAndClosedSessions() throws {
        let context = makeInMemoryContext()
        let projectRepository = ProjectRepository(modelContext: context)
        let sessionRepository = SessionRepository(modelContext: context)

        let acmeProject = Project(name: "Site", client: "Acme", dailyRate: 800, category: .work)
        let otherProject = Project(name: "App", client: "Other", dailyRate: 800, category: .work)
        try projectRepository.insert(acmeProject)
        try projectRepository.insert(otherProject)

        let today = Date.now
        try sessionRepository.insert(makeSession(project: acmeProject, date: today, durationSeconds: 3600))
        try sessionRepository.insert(makeSession(project: otherProject, date: today, durationSeconds: 3600))
        try sessionRepository.insert(makeSession(project: acmeProject, date: today, durationSeconds: 1800, status: .running))

        let vm = BillingViewModel(
            projectRepository: projectRepository,
            sessionRepository: sessionRepository,
            invoiceRepository: InvoiceRepository(modelContext: context, settingsRepository: SettingsRepository(modelContext: context)),
            settingsRepository: SettingsRepository(modelContext: context),
            exportService: ExportService()
        )
        vm.period = .today
        vm.selectedClient = "Acme"

        #expect(vm.previewLineItems.count == 1)
        #expect(vm.previewLineItems[0].durationSeconds == 3600)
    }

    @Test func generateInvoicePersistsWithSequentialNumberAndFreezesLineItems() throws {
        let context = makeInMemoryContext()
        let projectRepository = ProjectRepository(modelContext: context)
        let sessionRepository = SessionRepository(modelContext: context)
        let invoiceRepository = InvoiceRepository(modelContext: context, settingsRepository: SettingsRepository(modelContext: context))

        let project = Project(name: "Site", client: "Acme", dailyRate: 800, category: .work)
        try projectRepository.insert(project)
        try sessionRepository.insert(makeSession(project: project, date: .now, durationSeconds: 3600))

        let vm = BillingViewModel(
            projectRepository: projectRepository,
            sessionRepository: sessionRepository,
            invoiceRepository: invoiceRepository,
            settingsRepository: SettingsRepository(modelContext: context),
            exportService: ExportService()
        )
        vm.period = .today
        vm.selectedClient = "Acme"
        #expect(!vm.previewLineItems.isEmpty)

        vm.generateInvoice()

        #expect(vm.invoices.count == 1)
        #expect(vm.invoices[0].number == 1)
        #expect(vm.invoices[0].status == .pending)
        #expect(vm.invoices[0].lineItems.count == 1)

        try projectRepository.delete(project)

        #expect(vm.invoices[0].lineItems.count == 1)
    }

    @Test func generateInvoiceRejectsOverlappingPeriodForSameClient() throws {
        let context = makeInMemoryContext()
        let projectRepository = ProjectRepository(modelContext: context)
        let sessionRepository = SessionRepository(modelContext: context)
        let invoiceRepository = InvoiceRepository(modelContext: context, settingsRepository: SettingsRepository(modelContext: context))

        let project = Project(name: "Site", client: "Acme", dailyRate: 800, category: .work)
        try projectRepository.insert(project)
        let today = Date.now
        try sessionRepository.insert(makeSession(project: project, date: today, durationSeconds: 3600))

        let vm = BillingViewModel(
            projectRepository: projectRepository,
            sessionRepository: sessionRepository,
            invoiceRepository: invoiceRepository,
            settingsRepository: SettingsRepository(modelContext: context),
            exportService: ExportService()
        )
        vm.period = .today
        vm.selectedClient = "Acme"
        vm.generateInvoice()
        #expect(vm.invoices.count == 1)

        // Mesmo período novamente: deve ser rejeitado por sobreposição.
        vm.generateInvoice()

        #expect(vm.invoices.count == 1)
        #expect(vm.errorMessage != nil)
    }

    @Test func generateInvoiceDoesNothingWithoutSessions() throws {
        let context = makeInMemoryContext()
        let projectRepository = ProjectRepository(modelContext: context)
        let project = Project(name: "Site", client: "Acme", dailyRate: 800, category: .work)
        try projectRepository.insert(project)

        let vm = BillingViewModel(
            projectRepository: projectRepository,
            sessionRepository: SessionRepository(modelContext: context),
            invoiceRepository: InvoiceRepository(modelContext: context, settingsRepository: SettingsRepository(modelContext: context)),
            settingsRepository: SettingsRepository(modelContext: context),
            exportService: ExportService()
        )
        vm.selectedClient = "Acme"

        vm.generateInvoice()

        #expect(vm.invoices.isEmpty)
    }

    @Test func independentCurrenciesCanBeInvoicedForTheSameClientAndPeriod() throws {
        let context = makeInMemoryContext()
        let projects = ProjectRepository(modelContext: context)
        let sessions = SessionRepository(modelContext: context)
        let settings = SettingsRepository(modelContext: context)
        let date = Calendar.current.startOfDay(for: .now).addingTimeInterval(3600)
        let dollar = Project(name: "Dólar", client: "Cliente", dailyRate: 800, currency: .usd, category: .work)
        let euro = Project(name: "Euro", client: "Cliente", dailyRate: 400, currency: .eur, category: .work)
        for project in [dollar, euro] {
            try projects.insert(project)
            try sessions.insert(makeSession(project: project, date: date, durationSeconds: 3600))
        }
        let vm = BillingViewModel(
            projectRepository: projects,
            sessionRepository: sessions,
            invoiceRepository: InvoiceRepository(modelContext: context, settingsRepository: settings),
            settingsRepository: settings,
            exportService: ExportService()
        )
        vm.period = .today

        vm.selectedCurrency = .usd
        vm.generateInvoice()
        #expect(vm.periodOverlapsExistingInvoice)
        vm.selectedCurrency = .eur
        #expect(!vm.periodOverlapsExistingInvoice)
        vm.generateInvoice()

        #expect(vm.invoices.map(\.currency) == [.eur, .usd])
        #expect(vm.invoices.map(\.totalValue) == [50, 100])
        #expect(vm.invoices.map { $0.lineItems.map(\.projectName) } == [["Euro"], ["Dólar"]])
    }

    @Test func confirmedProjectSwitchRequiresReviewBeforeIssuingFromAnOldPreview() throws {
        let context = makeInMemoryContext()
        let projects = ProjectRepository(modelContext: context)
        let sessions = SessionRepository(modelContext: context)
        let settings = SettingsRepository(modelContext: context)
        let invoices = InvoiceRepository(modelContext: context, settingsRepository: settings)
        let timer = TimerService(sessionRepository: sessions, projectRepository: projects,
                                 idleDetectionService: IdleDetectionService(idleThresholdMinutes: 10))
        let a = Project(name: "A", client: "Acme", dailyRate: 800, category: .work)
        let b = Project(name: "B", client: "Outro", dailyRate: 800, category: .work)
        try projects.insert(a)
        try projects.insert(b)
        let start = Calendar.current.startOfDay(for: .now).addingTimeInterval(-43_200)
        try sessions.insert(makeSession(project: a, date: start, durationSeconds: 1_800))
        try timer.start(project: a, since: start.addingTimeInterval(3_600))
        defer { try? timer.stop() }
        let vm = BillingViewModel(projectRepository: projects, sessionRepository: sessions,
                                  invoiceRepository: invoices, settingsRepository: settings, exportService: ExportService())
        vm.period = .yesterday
        vm.selectedClient = a.client
        vm.notes = "Confirmar com o cliente"
        #expect(vm.previewTotalDuration == 1_800)
        let original = try #require(timer.activeSession)
        try timer.switchProject(to: b, since: start.addingTimeInterval(7_200), expectedSessionID: original.id)

        vm.generateInvoice()

        #expect(try invoices.fetchAll().isEmpty)
        #expect(try settings.current().lastInvoiceNumber == 0)
        #expect(vm.previewTotalDuration == 5_400)
        #expect(vm.previewTotalValue == 150)
        #expect(vm.notes == "Confirmar com o cliente")
        #expect(vm.errorMessage != nil)
        vm.generateInvoice()
        let invoice = try #require(invoices.fetchAll().first)
        #expect(invoice.number == 1)
        #expect(invoice.totalDurationSeconds == 5_400)
        #expect(invoice.totalValue == 150)
        #expect(invoice.notes == "Confirmar com o cliente")
        #expect(vm.errorMessage == nil)
    }

    @Test func recomputesBillingEvenWhenOnlyTheProjectRateChanged() throws {
        let context = makeInMemoryContext()
        let projects = ProjectRepository(modelContext: context)
        let sessions = SessionRepository(modelContext: context)
        let settings = SettingsRepository(modelContext: context)
        let invoices = InvoiceRepository(modelContext: context, settingsRepository: settings)
        let project = Project(name: "A", client: "Acme", dailyRate: 800, category: .work)
        try projects.insert(project)
        let start = Calendar.current.startOfDay(for: .now).addingTimeInterval(-43_200)
        try sessions.insert(makeSession(project: project, date: start, durationSeconds: 3_600))
        let vm = BillingViewModel(projectRepository: projects, sessionRepository: sessions,
                                  invoiceRepository: invoices, settingsRepository: settings, exportService: ExportService())
        vm.period = .yesterday
        #expect(vm.previewTotalValue == 100)
        let revision = sessions.dataRevision
        project.dailyRate = 1_600
        try projects.update(project)
        #expect(sessions.dataRevision == revision)

        vm.generateInvoice()

        #expect(try invoices.fetchAll().isEmpty)
        #expect(vm.previewTotalValue == 200)
        vm.generateInvoice()
        #expect(try invoices.fetchAll().map(\.totalValue) == [200])
    }

    @Test func automaticRefreshCannotIssueAnInvoiceInADifferentCurrencyThanTheDisplayedOne() throws {
        let context = makeInMemoryContext()
        let projects = ProjectRepository(modelContext: context)
        let sessions = SessionRepository(modelContext: context)
        let settings = SettingsRepository(modelContext: context)
        let invoices = InvoiceRepository(modelContext: context, settingsRepository: settings)
        let start = Calendar.current.startOfDay(for: .now).addingTimeInterval(-43_200)
        let a = Project(name: "A", client: "Acme", dailyRate: 800, currency: .usd, category: .work)
        let b = Project(name: "B", client: "Acme", dailyRate: 800, currency: .eur, category: .work)
        try projects.insert(a)
        try projects.insert(b)
        let dollarSession = makeSession(project: a, date: start, durationSeconds: 3_600)
        try sessions.insert(dollarSession)
        try sessions.insert(makeSession(project: b, date: start.addingTimeInterval(3_600), durationSeconds: 3_600))
        let vm = BillingViewModel(projectRepository: projects, sessionRepository: sessions,
                                  invoiceRepository: invoices, settingsRepository: settings, exportService: ExportService())
        vm.period = .yesterday
        vm.selectedCurrency = .usd
        let displayed = try #require(vm.invoicePreview)
        try sessions.delete(dollarSession)
        vm.generatePreview()
        #expect(vm.selectedCurrency == .eur)

        vm.generateInvoice(confirming: displayed)

        #expect(try invoices.fetchAll().isEmpty)
        #expect(vm.errorMessage != nil)
        vm.generateInvoice(confirming: vm.invoicePreview)
        #expect(try invoices.fetchAll().map(\.currency) == [.eur])
    }
}
