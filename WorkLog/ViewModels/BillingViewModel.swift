import Foundation
import Observation

@MainActor
@Observable
final class BillingViewModel {
    private let projectRepository: ProjectRepositoryProtocol
    private let sessionRepository: SessionRepositoryProtocol
    private let invoiceRepository: InvoiceRepositoryProtocol
    private let settingsRepository: SettingsRepositoryProtocol
    private let exportService: ExportServiceProtocol

    var period: ReportPeriod = .month {
        didSet { generatePreview() }
    }
    var customStart: Date = .now
    var customEnd: Date = .now
    var selectedClient: String? {
        didSet { generatePreview() }
    }
    var selectedCurrency: ProjectCurrency = .brl
    var notes: String = ""

    private(set) var availableClients: [String] = []
    private var lineItemsByCurrency: [ProjectCurrency: [InvoiceLineItem]] = [:]
    private var previewInterval: DateInterval?
    private(set) var invoices: [Invoice] = []
    var errorMessage: String?

    init(
        projectRepository: ProjectRepositoryProtocol,
        sessionRepository: SessionRepositoryProtocol,
        invoiceRepository: InvoiceRepositoryProtocol,
        settingsRepository: SettingsRepositoryProtocol,
        exportService: ExportServiceProtocol
    ) {
        self.projectRepository = projectRepository
        self.sessionRepository = sessionRepository
        self.invoiceRepository = invoiceRepository
        self.settingsRepository = settingsRepository
        self.exportService = exportService
        loadClients()
        loadInvoices()
        generatePreview()
    }

    var previewTotalValue: Decimal {
        previewLineItems.reduce(Decimal(0)) { $0 + $1.value }
    }

    var availableCurrencies: [ProjectCurrency] {
        ProjectCurrency.allCases.filter { lineItemsByCurrency[$0] != nil }
    }

    var previewLineItems: [InvoiceLineItem] {
        lineItemsByCurrency[selectedCurrency] ?? []
    }

    struct InvoicePreview: Equatable {
        let client: String
        let interval: DateInterval
        let currency: ProjectCurrency
        let items: [InvoiceLineItem]
    }

    var invoicePreview: InvoicePreview? {
        guard let client = selectedClient, let interval = previewInterval else { return nil }
        return InvoicePreview(client: client, interval: interval, currency: selectedCurrency, items: previewLineItems)
    }

    var previewTotalDuration: TimeInterval {
        previewLineItems.reduce(0) { $0 + $1.durationSeconds }
    }

    func loadClients() {
        do {
            let projects = try projectRepository.fetchAll(includeArchived: true)
            availableClients = Array(Set(projects.map(\.client))).sorted()
            if selectedClient == nil {
                selectedClient = availableClients.first
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func loadInvoices() {
        do {
            invoices = try invoiceRepository.fetchAll()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func generatePreview() {
        previewInterval = nil
        guard let client = selectedClient else {
            lineItemsByCurrency = [:]
            return
        }
        do {
            let interval = period.dateInterval(customStart: customStart, customEnd: customEnd)
            let sessions = try sessionRepository.fetchSessions(in: interval)
                .filter { $0.project?.client == client }
            let sessionsByCurrency = Dictionary(grouping: sessions) { $0.project?.currency ?? .brl }
            lineItemsByCurrency = sessionsByCurrency
                .mapValues { Self.groupByProjectAndDay($0, in: interval) }
                .filter { !$0.value.isEmpty }
            if lineItemsByCurrency[selectedCurrency] == nil, let first = availableCurrencies.first {
                selectedCurrency = first
            }
            previewInterval = interval
        } catch {
            lineItemsByCurrency = [:]
            errorMessage = error.localizedDescription
        }
    }

    /// Consolida sessões por projeto e dia, igual ao agrupamento usado nos Relatórios.
    private static func groupByProjectAndDay(_ sessions: [Session], in interval: DateInterval) -> [InvoiceLineItem] {
        var order: [String] = []
        var buckets: [String: [ReportRow]] = [:]
        for session in sessions {
            for row in session.recordedReportRows(in: interval) {
                let key = "\(session.project?.id.uuidString ?? "—")#\(row.date.timeIntervalSinceReferenceDate)"
                if buckets[key] == nil { buckets[key] = []; order.append(key) }
                buckets[key]?.append(row)
            }
        }
        return order.compactMap { key -> InvoiceLineItem? in
            guard let group = buckets[key], let first = group.first else { return nil }
            return InvoiceLineItem(date: first.date, projectName: first.projectName,
                durationSeconds: group.reduce(0) { $0 + $1.durationSeconds },
                value: group.reduce(Decimal(0)) { $0 + $1.estimatedValue })
        }.sorted { $0.date < $1.date }
    }

    /// Verifica a sobreposição para o cliente, a moeda e o período selecionados.
    var periodOverlapsExistingInvoice: Bool {
        guard let client = selectedClient else { return false }
        let interval = period.dateInterval(customStart: customStart, customEnd: customEnd)
        return (try? invoiceRepository.hasOverlap(
            client: client, start: interval.start, end: interval.end, excluding: nil, currency: selectedCurrency
        )) ?? false
    }

    func generateInvoice() {
        generateInvoice(confirming: invoicePreview)
    }

    func generateInvoice(confirming displayed: InvoicePreview?) {
        guard let displayed, !displayed.items.isEmpty else { return }
        // Uma troca no notch pode fechar outro ciclo enquanto a prévia está aberta.
        // Revalidar também tarifas, moeda e período antes de reservar o número da fatura.
        errorMessage = nil
        generatePreview()
        guard let current = invoicePreview else { return }
        guard current == displayed else {
            errorMessage = "A prévia mudou. Confira os valores atualizados antes de gerar a fatura novamente."
            return
        }
        let client = current.client
        let interval = current.interval
        do {
            guard try !invoiceRepository.hasOverlap(
                client: client, start: interval.start, end: interval.end, excluding: nil, currency: current.currency
            ) else {
                errorMessage = "Já existe uma fatura para \(client) em \(selectedCurrency.rawValue) com período sobreposto a este."
                return
            }
            let number = try invoiceRepository.nextNumber()
            let invoice = Invoice(
                number: number,
                client: client,
                periodStart: interval.start,
                periodEnd: interval.end,
                lineItems: current.items,
                currency: current.currency,
                notes: notes
            )
            try invoiceRepository.insert(invoice)
            notes = ""
            loadInvoices()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func toggleStatus(_ invoice: Invoice) {
        invoice.status = invoice.status == .pending ? .paid : .pending
        do {
            try invoiceRepository.update(invoice)
        } catch {
            errorMessage = error.localizedDescription
        }
        loadInvoices()
    }

    func delete(_ invoice: Invoice) {
        do {
            try invoiceRepository.delete(invoice)
        } catch {
            errorMessage = error.localizedDescription
        }
        loadInvoices()
    }

    func export(_ invoice: Invoice, to url: URL) throws {
        let settings = try settingsRepository.current()
        let document = InvoiceDocument(
            issuerName: settings.invoiceIssuerName,
            issuerDetails: settings.invoiceIssuerDetails,
            invoiceNumber: invoice.formattedNumber,
            issueDate: invoice.issueDate,
            client: invoice.client,
            periodStart: invoice.periodStart,
            periodEnd: invoice.periodEnd,
            lineItems: invoice.lineItems,
            totalDurationSeconds: invoice.totalDurationSeconds,
            totalValue: invoice.totalValue,
            currency: invoice.currency,
            notes: invoice.notes
        )
        try exportService.exportInvoice(document, to: url, includeLogo: settings.includeLogoInPDF)
    }

    #if DEBUG
    func setPreviewLineItemsForTesting(_ value: [InvoiceLineItem]) {
        lineItemsByCurrency[selectedCurrency] = value
    }
    #endif
}
