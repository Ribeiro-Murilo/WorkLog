import Foundation

nonisolated struct ActivityTimerState: Equatable {
    var sessionID: UUID?
    var projectID: UUID?
    var resumableProjectID: UUID?
    var resumableSessionID: UUID?
    var revision: Int = 0
    var syncRevision: Int = 0
}

nonisolated struct ActivitySuggestion: Identifiable, Equatable {
    enum Kind: Hashable { case switchProject, start, pause, resume }
    let id = UUID()
    let kind: Kind
    let projectID: UUID
    let timer: ActivityTimerState
    let since: Date
    let expires: Date
    let prefersRetroactive: Bool
    let appName: String
    let domain: String?
}

/// Somente propõe ações. Não recebe referências a sessões nem acesso ao cronômetro.
nonisolated struct ActivitySuggestionService {
    private struct Key: Hashable {
        let kind: ActivitySuggestion.Kind
        let projectID: UUID
        let source: String?
    }

    private var current: Key?
    private var timer: ActivityTimerState?
    private var since: Date?
    private var confidence: ActivityConfidence = .none
    private var cooldown: [Key: Date] = [:]
    private var presented: ActivitySuggestion?

    mutating func update(
        _ sample: ActivitySample?, timer newTimer: ActivityTimerState, preferences: ActivityPreferences, at now: Date
    ) -> ActivitySuggestion? {
        if timer != newTimer {
            reset()
            timer = newTimer
        }
        guard preferences.mode == .assistant, let sample, let key = key(for: sample, timer: newTimer) else {
            reset()
            return nil
        }
        if current != key {
            current = key
            since = now
            confidence = sample.confidence
            presented = nil
        }
        confidence = min(confidence, sample.confidence)
        if let presented {
            if now < presented.expires { return presented }
            dismiss(presented, at: presented.expires, for: TimeInterval(preferences.repeatMinutes * 60))
        }
        let delay: Int = switch key.kind {
        case .switchProject: preferences.switchSeconds
        case .start, .resume: preferences.startSeconds
        case .pause: preferences.pauseSeconds
        }
        guard let since, now.timeIntervalSince(since) >= TimeInterval(delay),
              now >= (cooldown[key] ?? .distantPast) else { return nil }
        cooldown = cooldown.filter { $0.value > now }
        let suggestion = ActivitySuggestion(
            kind: key.kind, projectID: key.projectID, timer: newTimer, since: since,
            expires: now.addingTimeInterval(TimeInterval(preferences.displaySeconds)),
            prefersRetroactive: preferences.allowRetroactive && confidence >= .high,
            appName: sample.appName, domain: sample.domain
        )
        presented = suggestion
        return suggestion
    }

    mutating func dismiss(_ suggestion: ActivitySuggestion, at now: Date, for duration: TimeInterval) {
        guard let current, presented?.id == suggestion.id else { return }
        cooldown[current] = now.addingTimeInterval(duration)
        presented = nil
    }

    mutating func reset() {
        current = nil
        presented = nil
        since = nil
        confidence = .none
    }

    private func key(for sample: ActivitySample, timer: ActivityTimerState) -> Key? {
        guard sample.rating != .ignored else { return nil }
        if sample.rating == .unproductive {
            guard timer.sessionID != nil, let active = timer.projectID else { return nil }
            return Key(kind: .pause, projectID: active, source: sample.domain ?? sample.bundleID)
        }
        guard let target = sample.projectID, sample.confidence >= .medium, target != timer.projectID else { return nil }
        if timer.sessionID != nil {
            return Key(kind: .switchProject, projectID: target, source: nil)
        }
        return Key(kind: timer.resumableProjectID == target ? .resume : .start, projectID: target, source: nil)
    }
}
