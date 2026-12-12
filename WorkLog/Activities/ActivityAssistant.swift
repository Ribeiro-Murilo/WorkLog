import Foundation
import Observation

/// Liga as sugestões à sessão vigente. A imagem do cronômetro é conferida novamente no clique.
@MainActor
@Observable
final class ActivityAssistant {
    private let timer: TimerServiceProtocol
    private let projects: ProjectRepositoryProtocol
    private let sessions: SessionRepositoryProtocol
    private let syncRevision: () -> Int
    @ObservationIgnored private var service = ActivitySuggestionService()
    @ObservationIgnored private var expiry: Task<Void, Never>?
    @ObservationIgnored private var cachedState: ActivityTimerState?
    private var presented: ActivitySuggestion?
    private(set) var projectName = ""
    private(set) var errorMessage: String?
    private var repeatInterval: TimeInterval = 900

    var suggestion: ActivitySuggestion? {
        guard let presented, matchesTimer(presented.timer) else { return nil }
        return presented
    }

    init(timer: TimerServiceProtocol, projects: ProjectRepositoryProtocol, sessions: SessionRepositoryProtocol,
         syncRevision: @escaping () -> Int) {
        self.timer = timer
        self.projects = projects
        self.sessions = sessions
        self.syncRevision = syncRevision
    }

    func observe(_ sample: ActivitySample?, preferences: ActivityPreferences, at now: Date) {
        guard preferences.mode == .assistant, let sample,
              (sample.projectID != nil && sample.confidence >= .medium) ||
                (timer.isRunning && sample.rating == .unproductive) else {
            invalidate()
            return
        }
        let state = timerState()
        let alert = service.update(sample, timer: state, preferences: preferences, at: now)
        guard presented?.id != alert?.id else { return }
        hide()
        guard let alert, let target = try? projects.fetch(by: alert.projectID), !target.isArchived else { return }
        projectName = target.activityLabel
        repeatInterval = TimeInterval(preferences.repeatMinutes * 60)
        presented = alert
        expiry = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(max(0, alert.expires.timeIntervalSinceNow))) }
            catch { return }
            self?.dismiss(alert)
        }
    }

    func dismiss(_ alert: ActivitySuggestion, remindSoon: Bool = false) {
        guard presented?.id == alert.id else { return }
        service.dismiss(alert, at: .now, for: remindSoon ? min(300, repeatInterval) : repeatInterval)
        hide()
    }

    func invalidate(clearDismissals: Bool = false) {
        if clearDismissals { service = ActivitySuggestionService() }
        else { service.reset() }
        cachedState = nil
        if presented != nil { hide() }
    }

    func accept(_ alert: ActivitySuggestion, retroactive: Bool) throws {
        let now = Date.now
        guard suggestion?.id == alert.id, now < alert.expires,
              let project = try projects.fetch(by: alert.projectID), !project.isArchived else {
            if presented?.id == alert.id { invalidate() }
            throw ActivityReconciliationError.sessionChanged
        }
        let boundary = retroactive ? alert.since : now
        do {
            switch alert.kind {
            case .start:
                try timer.start(project: project, since: boundary)
            case .switchProject:
                guard let id = alert.timer.sessionID else { throw ActivityReconciliationError.sessionChanged }
                try timer.switchProject(to: project, since: boundary, expectedSessionID: id)
            case .pause:
                guard timer.activeProject?.id == project.id,
                      try sessions.fetchActiveSession()?.id == alert.timer.sessionID else {
                    throw ActivityReconciliationError.sessionChanged
                }
                try timer.pause()
            case .resume:
                guard let paused = try timer.resumableSession(for: nil),
                      paused.id == alert.timer.resumableSessionID, paused.project?.id == project.id else {
                    invalidate()
                    throw ActivityReconciliationError.sessionChanged
                }
                try timer.resume()
            }
            invalidate()
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    private func hide() {
        expiry?.cancel()
        expiry = nil
        presented = nil
        errorMessage = nil
    }

    private func matchesTimer(_ state: ActivityTimerState) -> Bool {
        sessions.dataRevision == state.revision && syncRevision() == state.syncRevision
            && timer.activeSession?.id == state.sessionID
            && timer.activeProject?.id == state.projectID
    }

    private func timerState() -> ActivityTimerState {
        // Evita uma leitura do histórico inteiro a cada amostra.
        if let cachedState, matchesTimer(cachedState) { return cachedState }
        let paused = timer.isRunning ? nil : try? timer.resumableSession(for: nil)
        let state = ActivityTimerState(sessionID: timer.activeSession?.id, projectID: timer.activeProject?.id,
                                       resumableProjectID: paused?.project?.id, resumableSessionID: paused?.id,
                                       revision: sessions.dataRevision, syncRevision: syncRevision())
        cachedState = state
        return state
    }
}

extension Project {
    var activityLabel: String { client.isEmpty ? name : "\(name) · \(client)" }
}
