import Foundation
import Observation
import SystemConfiguration

@MainActor
@Observable
final class ActivityMonitorService {
    private let directory: URL?
    private let projects: ProjectRepositoryProtocol
    @ObservationIgnored private var repository: ActivityRepository?
    @ObservationIgnored private var loadFailure: Error?
    @ObservationIgnored private var recorder = ActivityRecorder()
    @ObservationIgnored private var observer: ActivitySystemObserver?
    @ObservationIgnored private var resumeTask: Task<Void, Never>?
    @ObservationIgnored private var lastCheckpoint: Date?
    @ObservationIgnored private var lastPrune: Date?
    @ObservationIgnored private var started = false

    private var settings = ActivitySettingsSnapshot()
    private(set) var revision = 0
    private(set) var historyRevision = 0
    private(set) var lastError: String?
    let assistant: ActivityAssistant

    var mode: ActivityMode { settings.preferences.mode }
    var preferences: ActivityPreferences { settings.preferences }
    var isPaused: Bool { settings.pausedUntil != nil }
    var pausedUntil: Date? { settings.pausedUntil }
    var suggestion: ActivitySuggestion? { assistant.suggestion }

    init(directory: URL?, timer: TimerServiceProtocol, projects: ProjectRepositoryProtocol,
         sessions: SessionRepositoryProtocol, syncRevision: @escaping () -> Int = { 0 }) {
        self.directory = directory
        self.projects = projects
        assistant = ActivityAssistant(timer: timer, projects: projects, sessions: sessions, syncRevision: syncRevision)
        // A primeira execução, sem consentimento, não deve sequer criar o banco.
        if let directory, FileManager.default.fileExists(atPath: directory.path) {
            do {
                settings = try store().loadSettings()
                if let until = settings.pausedUntil, until <= .now { settings.pausedUntil = nil }
            } catch {
                loadFailure = error
                lastError = "Não foi possível carregar as atividades locais. \(error.localizedDescription)"
            }
        }
    }

    /// Chamado apenas na inicialização da aplicação, nunca pelas telas ou prévias.
    func start() {
        guard !started else { return }
        started = true
        if repository != nil, loadFailure == nil { prune(at: .now) }
        refreshSource()
    }

    func stop() {
        started = false
        stopSource()
    }

    func configure(_ preferences: ActivityPreferences) throws {
        var next = settings
        do {
            next.preferences = try preferences.validated()
            if next.preferences.mode == .disabled { next.pausedUntil = nil }
            try apply(next)
        } catch {
            if preferences.mode == .disabled && mode != .disabled {
                // Um campo inválido ou erro de disco não pode manter a coleta em andamento.
                stopSource()
                settings.preferences.mode = .disabled
                settings.pausedUntil = nil
                do { try store().saveSettings(settings) } catch {
                    lastError = "Coleta interrompida neste processo. Não foi possível salvar a desativação para o próximo início."
                }
            }
            throw error
        }
    }

    func identifiers(for projectID: UUID) -> ProjectIdentifiers {
        settings.identifiers[projectID] ?? ProjectIdentifiers()
    }

    func setIdentifiers(_ identifiers: ProjectIdentifiers, for projectID: UUID) throws {
        var next = settings
        let validated = try identifiers.validated()
        next.identifiers[projectID] = validated.isEmpty ? nil : validated
        try apply(next)
    }

    func pause(for duration: TimeInterval) {
        guard mode != .disabled, duration > 0, duration.isFinite else { return }
        var next = settings
        next.pausedUntil = Date.now.addingTimeInterval(duration)
        do { try apply(next) } catch {
            // Mesmo se o disco falhar, a pausa solicitada deve valer neste processo.
            stopSource()
            settings = next
            lastError = "Coleta pausada apenas até sair do app. \(error.localizedDescription)"
            refreshSource()
        }
    }

    func resume() {
        guard isPaused else { return }
        var next = settings
        next.pausedUntil = nil
        do { try apply(next) } catch { lastError = error.localizedDescription }
    }

    func records(in interval: DateInterval) throws -> [ActivityRecord] {
        if let loadFailure, repository == nil { throw loadFailure }
        if repository != nil, loadFailure == nil,
           lastPrune.map({ Date.now.timeIntervalSince($0) >= 86_400 }) ?? true { prune(at: .now) }
        var result = try repository?.records(in: interval) ?? []
        if let current = recorder.current, current.end > current.start,
           current.end > interval.start, current.start < interval.end {
            if let index = result.lastIndex(where: { $0.id == current.id }) { result[index] = current }
            else { result.append(current) }
        }
        return result
    }

    func clearHistory() throws {
        if let loadFailure, repository == nil { throw loadFailure }
        observer = nil
        defer { refreshSource() }
        try repository?.clear()
        resetRecorder()
        assistant.invalidate(clearDismissals: true)
        lastCheckpoint = nil
        historyRevision += 1
        revision += 1
    }

    func accept(_ alert: ActivitySuggestion, retroactive: Bool) throws {
        guard mode == .assistant, !isPaused else { throw ActivityReconciliationError.sessionChanged }
        try assistant.accept(alert, retroactive: retroactive && preferences.allowRetroactive)
    }

    func process(_ context: ActivityContext?, windowID: Int = 0, idle: Bool = false,
                 playing: Bool = false, at now: Date) {
        guard mode != .disabled, !isPaused else { return }
        if let last = recorder.lastObserved {
            guard now >= last else {
                assistant.invalidate()
                return
            }
            if now.timeIntervalSince(last) > ActivityRecorder.maxGap { assistant.invalidate() }
        }
        let sample = context.flatMap {
            ActivityCapturePolicy(preferences: preferences, identifiers: activeIdentifiers())
                .sample($0, windowID: windowID, idle: idle, playing: playing)
        }
        record(sample, at: now)
        assistant.observe(sample, preferences: preferences, at: now)
        if lastPrune.map({ now.timeIntervalSince($0) >= 86_400 }) ?? true { prune(at: now) }
    }

    /// Exclui vínculos inativos antes de autorizar um domínio ou resolver um empate.
    private func activeIdentifiers() -> [UUID: ProjectIdentifiers] {
        guard preferences.readWindows, !settings.identifiers.isEmpty,
              let active = try? projects.fetchAll(includeArchived: false) else { return [:] }
        let ids = Set(active.map(\.id))
        return settings.identifiers.filter { ids.contains($0.key) }
    }

    private func store() throws -> ActivityRepository {
        if let repository { return repository }
        let result = try ActivityRepository(directory: directory)
        repository = result
        return result
    }

    private func apply(_ next: ActivitySettingsSnapshot) throws {
        guard next != settings else { return }
        try store().saveSettings(next)
        stopSource()
        settings = next
        loadFailure = nil
        if !started { resetRecorder() }
        prune(at: .now)
        refreshSource()
    }

    private func resetRecorder() {
        if mode == .disabled {
            recorder = ActivityRecorder()
        } else {
            recorder = ActivityRecorder(userName: NSUserName(),
                                        computerName: SCDynamicStoreCopyComputerName(nil, nil) as String?
                                            ?? ProcessInfo.processInfo.hostName)
        }
    }

    private func refreshSource() {
        guard started, mode != .disabled else { return }
        if let until = pausedUntil {
            resumeTask?.cancel()
            resumeTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow))) }
                catch { return }
                self?.resume()
            }
            return
        }
        resetRecorder()
        observer = ActivitySystemObserver(preferences: preferences) { [weak self] context, window, idle, playing, at in
            self?.process(context, windowID: window, idle: idle, playing: playing, at: at)
        }
        observer?.start()
    }

    private func stopSource() {
        observer = nil
        resumeTask?.cancel()
        resumeTask = nil
        record(nil, at: .now)
        assistant.invalidate(clearDismissals: true)
    }

    private func record(_ sample: ActivitySample?, at now: Date) {
        let closed = recorder.observe(sample, at: now)
        if closed != nil || sample == nil { lastCheckpoint = nil }
        var pending = closed
        if let current = recorder.current, now.timeIntervalSince(lastCheckpoint ?? current.start) >= 30 {
            pending = current
            lastCheckpoint = now
        }
        guard let pending else { return }
        do {
            try store().save(pending)
            lastError = nil
            revision += 1
        } catch {
            lastError = "Não foi possível salvar o intervalo. \(error.localizedDescription)"
        }
    }

    private func prune(at now: Date) {
        lastPrune = now
        guard let cutoff = Calendar.current.date(byAdding: .day, value: -preferences.retentionDays, to: now) else { return }
        do {
            try repository?.prune(before: cutoff)
            historyRevision += 1
            revision += 1
        } catch { lastError = error.localizedDescription }
    }
}
