import Foundation

enum ActivityReconciliationError: LocalizedError, Equatable {
    case sessionChanged
    case projectUnavailable
    case invalidPeriods
    case pendingChanges
    case pauseBeforeReview
    case unavailable

    var errorDescription: String? {
        switch self {
        case .sessionChanged:
            return "O apontamento mudou ou o intervalo inclui uma pausa. Revise os horários atuais."
        case .projectUnavailable:
            return "Selecione outro projeto que esteja disponível e não esteja arquivado."
        case .invalidPeriods:
            return "Os ciclos ou a duração desta sessão precisam de revisão antes do ajuste."
        case .pendingChanges:
            return "Há alterações pendentes. Salve as edições antes de ajustar o apontamento."
        case .pauseBeforeReview:
            return "Pause o cronômetro para ajustar um ciclo anterior desta sessão. Assim a correção pode ser sincronizada sem duplicar tempo."
        case .unavailable:
            return "Este cronômetro não permite ajustar apontamentos."
        }
    }
}

/// A troca ao vivo transfere o trecho aberto. A revisão histórica move somente a faixa
/// confirmada e pode deixar a origem com dois trechos, inclusive um ainda aberto.
@MainActor
struct ActivityReconciliation {
    private let source: Session
    private let target: Project
    private let moved: SessionWorkPeriod
    private let remaining: [SessionWorkPeriod]

    init(source: Session, target: Project, moving moved: SessionWorkPeriod) throws {
        guard let project = source.project, project.id != target.id else {
            throw ActivityReconciliationError.projectUnavailable
        }
        var periods = try Self.validatedPeriods(of: source)
        guard let index = periods.firstIndex(where: { period in
            guard period.start <= moved.start else { return false }
            guard let end = period.end else { return true }
            return moved.end.map { $0 <= end } ?? false
        }) else { throw ActivityReconciliationError.sessionChanged }

        let original = periods[index]
        // Outro Mac ainda enxerga a última pausa integral enquanto a sessão
        // está aberta. Publicar só o destino duplicaria parte daquele ciclo.
        if source.status == .running && original.end != nil {
            throw ActivityReconciliationError.pauseBeforeReview
        }
        var kept: [SessionWorkPeriod] = []
        if original.start < moved.start {
            kept.append(.init(start: original.start, end: moved.start))
        }
        if let end = moved.end, end < (original.end ?? .distantFuture) {
            kept.append(.init(start: end, end: original.end))
        }
        periods.replaceSubrange(index...index, with: kept)
        self.source = source
        self.target = target
        self.moved = moved
        self.remaining = periods
    }

    /// Executar dentro de saveReconciliation. Quando todo o registro muda de
    /// projeto, sua identidade e anotação são mantidas sem gerar um ciclo vazio.
    func apply() throws -> Session {
        source.updatedAt = .now
        guard let first = remaining.first, let last = remaining.last else {
            source.project = target
            source.category = target.category
            return source
        }
        if first.start != source.workPeriods.first?.start {
            source.startTime = first.start
            source.date = Calendar.current.startOfDay(for: first.start)
        }
        source.workPeriodsData = try JSONEncoder().encode(remaining)
        source.durationSeconds = Self.closedDuration(remaining)
        source.endTime = last.end
        if moved.end == nil { source.status = .paused }
        return try Self.makeSession(project: target, period: moved)
    }

    static func makeSession(project: Project, period: SessionWorkPeriod) throws -> Session {
        let session = Session(project: project, date: period.start, startTime: period.start,
                              endTime: period.end, durationSeconds: closedDuration([period]),
                              category: project.category, status: period.end == nil ? .running : .completed)
        session.workPeriodsData = try JSONEncoder().encode([period])
        return session
    }

    private static func closedDuration(_ periods: [SessionWorkPeriod]) -> TimeInterval {
        periods.reduce(0) { $0 + ($1.end?.timeIntervalSince($1.start) ?? 0) }
    }

    private static func validatedPeriods(of session: Session) throws -> [SessionWorkPeriod] {
        // O fallback permissivo usado para exibição não pode substituir um histórico
        // corrompido, nem transformar uma duração ajustada do legado em tempo real.
        let periods: [SessionWorkPeriod]
        if let data = session.workPeriodsData {
            guard let decoded = try? JSONDecoder().decode([SessionWorkPeriod].self, from: data) else {
                throw ActivityReconciliationError.invalidPeriods
            }
            periods = decoded
        } else {
            periods = [.init(start: session.startTime, end: session.endTime)]
        }
        guard let last = periods.last, last.end == session.endTime,
              (last.end == nil) == (session.status == .running),
              abs(closedDuration(periods) - session.durationSeconds) < 0.000_001 else {
            throw ActivityReconciliationError.invalidPeriods
        }
        var previousEnd: Date?
        for (index, period) in periods.enumerated() {
            guard period.start.timeIntervalSinceReferenceDate.isFinite,
                  previousEnd.map({ $0 <= period.start }) ?? true else {
                throw ActivityReconciliationError.invalidPeriods
            }
            if let end = period.end {
                guard end.timeIntervalSinceReferenceDate.isFinite, end > period.start else {
                    throw ActivityReconciliationError.invalidPeriods
                }
            } else if index != periods.count - 1 {
                throw ActivityReconciliationError.invalidPeriods
            }
            previousEnd = period.end
        }
        return periods
    }
}
