import Foundation

nonisolated struct ActivityPreferences: Equatable, Codable {
    var mode: ActivityMode = .disabled
    var readWindows = false
    var rules: [ActivityRule] = []
    var allowedDomains: [String] = []
    var privateDomains: [String] = []
    var idleMinutes = 10
    var switchSeconds = 60
    var startSeconds = 180
    var pauseSeconds = 300
    var repeatMinutes = 15
    var displaySeconds = 15
    var allowRetroactive = true
    var retentionDays = 90

    func validated() throws -> Self {
        var copy = self
        copy.allowedDomains = try Self.domains(allowedDomains)
        copy.privateDomains = try Self.domains(privateDomains)
        for index in copy.rules.indices {
            let domain = copy.rules[index].domain.trimmingCharacters(in: .whitespacesAndNewlines)
            if !domain.isEmpty {
                guard let host = ActivityDomain.normalized(domain) else { throw InvalidSettings.domain }
                copy.rules[index].domain = host
            }
        }
        guard (1...120).contains(idleMinutes), (1...365).contains(retentionDays),
              (5...120).contains(displaySeconds), (1...180).contains(repeatMinutes),
              [switchSeconds, startSeconds, pauseSeconds].allSatisfy({ (5...3_600).contains($0) })
        else { throw InvalidSettings.limits }
        return copy
    }

    private static func domains(_ values: [String]) throws -> [String] {
        var results: [String] = []
        for value in values where !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            guard let domain = ActivityDomain.normalized(value) else { throw InvalidSettings.domain }
            if !results.contains(domain) { results.append(domain) }
        }
        return results
    }

    enum InvalidSettings: LocalizedError {
        case domain, limits
        var errorDescription: String? {
            switch self {
            case .domain: "Informe apenas domínios, como github.com, sem protocolo, caminho ou porta."
            case .limits: "Confira os limites de inatividade, alertas e retenção."
            }
        }
    }
}

nonisolated struct ActivitySettingsSnapshot: Equatable, Codable {
    var preferences = ActivityPreferences()
    var identifiers: [UUID: ProjectIdentifiers] = [:]
    var pausedUntil: Date?
}
