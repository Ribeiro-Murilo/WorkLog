import Foundation

/// O identificador efêmero separa janelas sem gravar títulos ou identificadores do sistema.
nonisolated struct ActivitySample: Equatable, Sendable {
    var bundleID: String
    var appName: String
    var windowID: Int
    var domain: String?
    var category: ActivityCategory = .other
    var rating: ActivityRating = .unclassified
    var projectID: UUID?
    var confidence: ActivityConfidence = .none
}

nonisolated struct ActivityCapturePolicy {
    let preferences: ActivityPreferences
    let identifiers: [UUID: ProjectIdentifiers]

    func sample(_ input: ActivityContext, windowID: Int, idle: Bool, playing: Bool) -> ActivitySample? {
        guard preferences.mode != .disabled else { return nil }
        var context = preferences.readWindows ? input : ActivityContext(bundleID: input.bundleID, appName: input.appName)
        let host = context.domain.flatMap(ActivityDomain.normalized)
        let privateHosts = preferences.privateDomains + preferences.rules.compactMap { rule in
            rule.rating == .ignored && !rule.domain.isEmpty ? rule.domain : nil
        }
        if let host {
            guard !preferences.privateDomains.contains(where: { ActivityDomain.matches(host, rule: $0) }) else { return nil }
        } else if !privateHosts.isEmpty, context.isBrowser {
            // Sem um domínio confiável não há como descartar um site privado com segurança.
            return nil
        }

        // Avalie exclusões antes da redação. Uma regra para outro aplicativo ou
        // título não autoriza guardar o domínio deste contexto.
        let matching = preferences.rules.filter { $0.matches(context) }
        guard !matching.contains(where: { $0.rating == .ignored }) else { return nil }
        let allowed = preferences.allowedDomains + matching.map(\.domain) + identifiers.values.flatMap(\.domains)
        let authorizedHost = host.flatMap { observed in
            allowed.compactMap(ActivityDomain.normalized)
                .filter { ActivityDomain.matches(observed, rule: $0) }.max(by: { $0.count < $1.count })
        }
        if authorizedHost == nil {
            context.domain = nil
            if host != nil { context.repository = nil }
        }
        let classification = ActivityClassificationService.classify(context, rules: matching)
        guard classification.rating != .ignored,
              !idle || (playing && [.media, .entertainment].contains(classification.category)) else { return nil }
        let detected = ProjectDetectionService.detect(context, identifiers: identifiers)
        return ActivitySample(
            bundleID: context.bundleID, appName: context.appName, windowID: preferences.readWindows ? windowID : 0,
            domain: authorizedHost, category: classification.category, rating: classification.rating,
            projectID: detected.projectID, confidence: detected.confidence
        )
    }
}

extension ActivityContext {
    nonisolated var isBrowser: Bool {
        ActivityClassificationService.classify(ActivityContext(bundleID: bundleID, appName: appName), rules: []).category == .browsing
            || ["com.brave.browser", "com.microsoft.edgemac", "company.thebrowser.browser", "com.operasoftware.opera",
                "com.google.chrome.canary", "org.mozilla.firefoxdeveloperedition", "com.apple.safaritechnologypreview",
                "com.vivaldi.vivaldi", "com.duckduckgo.macos.browser", "app.zen-browser.zen"].contains(bundleID.lowercased())
    }
}

nonisolated struct ActivityAvailability {
    enum Reason { case session, locked, display, sleep }
    private var reasons: Set<Reason> = []
    var canCollect: Bool { reasons.isEmpty }
    var waitingOnlyForUnlock: Bool { reasons == [.locked] }
    mutating func update(_ reason: Reason, suspended: Bool) {
        if suspended { reasons.insert(reason) } else { reasons.remove(reason) }
    }
}

/// Máquina de estados sem dependência de um cronômetro de trabalho.
nonisolated struct ActivityRecorder {
    static let maxGap: TimeInterval = 12
    private let userName: String
    private let computerName: String
    private var sample: ActivitySample?
    private(set) var current: ActivityRecord?
    private(set) var lastObserved: Date?

    init(userName: String = "", computerName: String = "") {
        self.userName = userName
        self.computerName = computerName
    }

    mutating func observe(_ newSample: ActivitySample?, at now: Date) -> ActivityRecord? {
        // Mudança de relógio: não reabrir um intervalo sobre tempo já contabilizado.
        guard lastObserved.map({ now >= $0 }) ?? true else { return nil }
        let gap = lastObserved.map { now.timeIntervalSince($0) > Self.maxGap } ?? false
        lastObserved = now
        if !gap { current?.end = now }
        if !gap && sample == newSample { return nil }

        let finished = current
        sample = newSample
        current = newSample.map {
            ActivityRecord(
                start: now, end: now, bundleID: $0.bundleID, appName: $0.appName, domain: $0.domain,
                category: $0.category, rating: $0.rating, projectID: $0.projectID, confidence: $0.confidence,
                userName: userName, computerName: computerName
            )
        }
        guard let finished, finished.end > finished.start else { return nil }
        return finished
    }
}
