import Foundation

extension ActivityTimelineRow {
    /// Uma fatura é uma fotografia do período do cliente e moeda. A revisão
    /// pode mudar as estimativas futuras, mas nunca reescreve essa fotografia.
    func overlapsInvoice(targetID: UUID, selection: DateInterval, projects: ProjectRepositoryProtocol,
                         invoices: InvoiceRepositoryProtocol) throws -> Bool {
        for id in Set([targetID, source?.projectID].compactMap({ $0 })) {
            guard let project = try projects.fetch(by: id) else { throw ActivityReconciliationError.projectUnavailable }
            if try invoices.hasOverlap(client: project.client, start: selection.start, end: selection.end,
                                       excluding: nil, currency: project.currency) { return true }
        }
        return false
    }

    /// A tela pode estar aberta durante uma edição manual ou sincronização.
    /// A confirmação só vale para a sessão e a versão vistas na revisão.
    func confirm(targetID: UUID, selection: DateInterval? = nil, projects: ProjectRepositoryProtocol,
                 sessions: SessionRepositoryProtocol, timer: TimerServiceProtocol) throws {
        guard canReview else {
            throw ActivityReconciliationError.sessionChanged
        }
        let interval = selection ?? self.interval
        guard interval.duration > 0, interval.end <= .now,
              self.interval.start <= interval.start, interval.end <= self.interval.end else {
            throw ValidationError.invalidDateRange
        }
        guard let target = try projects.fetch(by: targetID), !target.isArchived else {
            throw ActivityReconciliationError.projectUnavailable
        }
        if let source {
            let current = try sessions.fetchSessions(in: interval)
            guard current.count == 1, let session = current.first,
                  session.id == source.sessionID, session.project?.id == source.projectID,
                  session.updatedAt == source.updatedAt,
                  session.occupiedWorkIntervals.contains(source.interval) else {
                throw ActivityReconciliationError.sessionChanged
            }
            try timer.reassign(interval: interval, from: source.sessionID, to: target)
        } else {
            // A sessão não inclui nome do aplicativo, domínio, usuário ou computador.
            try timer.addManualSession(project: target, startTime: interval.start, endTime: interval.end, note: "")
        }
    }
}
