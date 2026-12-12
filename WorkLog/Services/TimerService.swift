import Foundation
import Observation

@MainActor
protocol TimerServiceProtocol: AnyObject {
    var activeSession: Session? { get }
    var activeProject: Project? { get }
    var elapsed: TimeInterval { get }
    var isRunning: Bool { get }

    func start(project: Project) throws
    func start(project: Project, since start: Date) throws
    func switchProject(to project: Project, since start: Date, expectedSessionID: UUID) throws
    func reassign(interval: DateInterval, from sessionID: UUID, to project: Project) throws
    func pause() throws
    func resume() throws
    func resume(project: Project) throws
    func resumableSession(for project: Project?) throws -> Session?
    func stop() throws
    func addManualSession(project: Project, startTime: Date, endTime: Date, note: String) throws
}

// Cronômetros de pré-visualização não oferecem reconciliação.
extension TimerServiceProtocol {
    func start(project: Project, since start: Date) throws {
        throw ActivityReconciliationError.unavailable
    }

    func switchProject(to project: Project, since start: Date, expectedSessionID: UUID) throws {
        throw ActivityReconciliationError.unavailable
    }

    func reassign(interval: DateInterval, from sessionID: UUID, to project: Project) throws {
        throw ActivityReconciliationError.unavailable
    }
}

@MainActor
@Observable
final class TimerService: TimerServiceProtocol {
    private(set) var activeSession: Session?
    private(set) var activeProject: Project?
    private(set) var elapsed: TimeInterval = 0

    var isRunning: Bool { activeSession != nil }

    private let sessionRepository: SessionRepositoryProtocol
    private let projectRepository: ProjectRepositoryProtocol
    private let validationService: ValidationServiceProtocol
    private let idleDetectionService: IdleDetectionServiceProtocol
    private var tickTask: Task<Void, Never>?

    init(
        sessionRepository: SessionRepositoryProtocol,
        projectRepository: ProjectRepositoryProtocol,
        validationService: ValidationServiceProtocol? = nil,
        idleDetectionService: IdleDetectionServiceProtocol
    ) {
        self.sessionRepository = sessionRepository
        self.projectRepository = projectRepository
        self.validationService = validationService ?? ValidationService()
        self.idleDetectionService = idleDetectionService

        refreshAfterImport()

        self.idleDetectionService.onShouldAutoPause = { [weak self] in
            try? self?.pause()
        }
    }

    func refreshAfterImport() {
        if let session = try? sessionRepository.fetchActiveSession() {
            activate(session)
        } else {
            clearActiveSession()
        }
    }

    private func activate(_ session: Session, at now: Date = .now) {
        activeSession = session
        activeProject = session.project
        elapsed = session.elapsedDuration(at: now)
        startTicking()
    }

    func start(project: Project) throws {
        let target = try availableProject(project)
        let current = try sessionRepository.fetchActiveSession()
        let now = Date.now
        try validateAdjustment(start: now, end: nil, excluding: current?.id)
        let session = try sessionRepository.saveReconciliation(preserving: current) {
            if let current { try close(current, status: .paused, at: now) }
            return try ActivityReconciliation.makeSession(project: target, period: .init(start: now, end: nil))
        }
        activate(session, at: now)
    }

    func pause() throws {
        try closeCurrentRunningSession(status: .paused)
    }

    /// A pausa só continua enquanto for o último intervalo no escopo solicitado.
    /// Consultar o repositório também protege atalhos e painéis que ficaram abertos.
    func resumableSession(for project: Project?) throws -> Session? {
        // Fetches não notificam Observation quando uma sessão entra/sai do resultado.
        // A revisão publica as mudanças de coleção para os controles já visíveis.
        _ = sessionRepository.dataRevision
        let latest: Session?
        if let project {
            guard let persistedProject = try projectRepository.fetch(by: project.id),
                  !persistedProject.isArchived else { return nil }
            latest = try sessionRepository.fetchAll(for: persistedProject).max { $0.latestActivity < $1.latestActivity }
        } else {
            guard !isRunning, try sessionRepository.fetchActiveSession() == nil else { return nil }
            latest = try sessionRepository.fetchAll(for: nil).max { $0.latestActivity < $1.latestActivity }
        }
        guard let latest, latest.status == .paused, latest.endTime != nil,
              let projectID = latest.project?.id,
              let persistedProject = try projectRepository.fetch(by: projectID),
              !persistedProject.isArchived else { return nil }
        return latest
    }

    func resume() throws {
        guard let session = try resumableSession(for: nil) else { return }
        try resume(session: session)
    }

    func resume(project: Project) throws {
        guard let session = try resumableSession(for: project) else { return }
        try resume(session: session)
    }

    private func resume(session: Session) throws {
        let current = try sessionRepository.fetchActiveSession()
        let now = Date.now
        // A única reserva que termina aqui é a sessão que será pausada.
        try validateAdjustment(start: now, end: nil, excluding: current?.id)
        // Materializa o legado antes de remover seu fechamento, preservando a duração.
        var periods = session.workPeriods
        let accumulated = periods.reduce(0) { total, period in
            total + max(0, (period.end ?? period.start).timeIntervalSince(period.start))
        }
        periods.append(SessionWorkPeriod(start: now, end: nil))
        try sessionRepository.saveReconciliation(preserving: current) {
            if let current { try close(current, status: .paused, at: now) }
            session.workPeriodsData = try JSONEncoder().encode(periods)
            session.durationSeconds = accumulated
            session.endTime = nil
            session.status = .running
            session.updatedAt = now
            return session
        }
        activate(session, at: now)
    }

    func stop() throws {
        try closeCurrentRunningSession(status: .completed)
    }

    func addManualSession(project: Project, startTime: Date, endTime: Date, note: String) throws {
        let project = try availableProject(project)
        try validationService.validateSessionFields(project: project, startTime: startTime, endTime: endTime)
        guard try !sessionRepository.hasOverlap(start: startTime, end: endTime, excluding: nil) else {
            throw ValidationError.overlappingSession
        }
        try sessionRepository.saveReconciliation {
            Session(
                project: project,
                date: startTime,
                startTime: startTime,
                endTime: endTime,
                durationSeconds: endTime.timeIntervalSince(startTime),
                note: note,
                category: project.category,
                status: .completed
            )
        }
    }

    private func closeCurrentRunningSession(status: SessionStatus) throws {
        guard let session = try sessionRepository.fetchActiveSession() ?? activeSession,
              session.status == .running else { return }
        try sessionRepository.saveReconciliation(preserving: session) {
            try close(session, status: status, at: .now)
            return session
        }
        clearActiveSession()
    }

    private func close(_ session: Session, status: SessionStatus, at now: Date) throws {
        var periods = session.workPeriods
        for index in periods.indices where periods[index].end == nil {
            periods[index].end = max(now, periods[index].start)
        }
        session.workPeriodsData = try JSONEncoder().encode(periods)
        session.endTime = now
        session.durationSeconds = periods.reduce(0) { total, period in
            total + max(0, (period.end ?? period.start).timeIntervalSince(period.start))
        }
        session.status = status
        session.updatedAt = now
    }

    private func clearActiveSession() {
        stopTicking()
        activeSession = nil
        activeProject = nil
        elapsed = 0
    }

    private func startTicking() {
        tickTask?.cancel()
        tickTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let session = self.activeSession else { return }
                self.elapsed = session.elapsedDuration()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func stopTicking() {
        tickTask?.cancel()
        tickTask = nil
    }
}

// MARK: - Ajustes confirmados pelo assistente e pela linha do tempo

extension TimerService {
    /// Uma sugestão de início nunca deve pausar um timer iniciado desde o alerta.
    func start(project: Project, since start: Date) throws {
        guard !isRunning, try sessionRepository.fetchActiveSession() == nil else {
            throw ActivityReconciliationError.sessionChanged
        }
        let target = try availableProject(project)
        try validateAdjustment(start: start, end: nil, excluding: nil)
        let session = try sessionRepository.saveReconciliation {
            try ActivityReconciliation.makeSession(project: target, period: .init(start: start, end: nil))
        }
        activate(session)
    }

    func switchProject(to project: Project, since start: Date, expectedSessionID: UUID) throws {
        guard activeSession?.id == expectedSessionID,
              let source = try sessionRepository.fetchActiveSession(),
              source.id == expectedSessionID, source.project?.id == activeProject?.id else {
            throw ActivityReconciliationError.sessionChanged
        }
        let target = try availableProject(project)
        let adjustment = try ActivityReconciliation(source: source, target: target, moving: .init(start: start, end: nil))
        try validateAdjustment(start: start, end: nil, excluding: source.id)
        let session = try sessionRepository.saveReconciliation(adjustment.apply)
        activate(session)
    }

    func reassign(interval: DateInterval, from sessionID: UUID, to project: Project) throws {
        guard let source = try sessionRepository.fetchAll(for: nil).first(where: { $0.id == sessionID }),
              (source.status == .running) == (activeSession?.id == sessionID) else {
            throw ActivityReconciliationError.sessionChanged
        }
        let target = try availableProject(project)
        let period = SessionWorkPeriod(start: interval.start, end: interval.end)
        let adjustment = try ActivityReconciliation(source: source, target: target, moving: period)
        try validateAdjustment(start: interval.start, end: interval.end, excluding: sessionID)
        try sessionRepository.saveReconciliation(adjustment.apply)
        if activeSession?.id == sessionID { elapsed = source.elapsedDuration() }
    }

    private func availableProject(_ project: Project) throws -> Project {
        guard let persisted = try projectRepository.fetch(by: project.id), !persisted.isArchived else {
            throw ActivityReconciliationError.projectUnavailable
        }
        return persisted
    }

    private func validateAdjustment(start: Date, end: Date?, excluding id: UUID?) throws {
        let now = Date.now
        guard start.timeIntervalSinceReferenceDate.isFinite, start <= now,
              end.map({ $0.timeIntervalSinceReferenceDate.isFinite && $0 > start && $0 <= now }) ?? true else {
            throw ValidationError.invalidDateRange
        }
        // Um intervalo aberto reserva também os horários futuros.
        guard try !sessionRepository.hasOverlap(start: start, end: end ?? .distantFuture, excluding: id) else {
            throw ValidationError.overlappingSession
        }
    }
}
