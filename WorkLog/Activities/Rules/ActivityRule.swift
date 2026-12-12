import Foundation

/// Os filtros são definidos pelo usuário. Nunca preenchemos uma regra com o título observado.
nonisolated struct ActivityRule: Identifiable, Codable, Equatable {
    var id = UUID()
    var bundleID = ""
    var appName = ""
    var domain = ""
    var titleContains = ""
    var category: ActivityCategory = .other
    var rating: ActivityRating = .unclassified

    var hasApplication: Bool { !bundleID.trimmed.isEmpty || !appName.trimmed.isEmpty }
    var isApplicationOnly: Bool { hasApplication && domain.trimmed.isEmpty && titleContains.trimmed.isEmpty }

    /// Um filtro de contexto vale mais que o aplicativo genérico.
    var specificity: Int {
        (hasApplication ? 1 : 0) + (domain.trimmed.isEmpty ? 0 : 2) + (titleContains.trimmed.isEmpty ? 0 : 2)
    }

    func matches(_ context: ActivityContext) -> Bool {
        guard specificity > 0 else { return false }
        if !bundleID.trimmed.isEmpty {
            guard bundleID.trimmed.caseInsensitiveCompare(context.bundleID) == .orderedSame else { return false }
        } else if hasApplication, !context.matchesApplication(appName) {
            return false
        }
        if !domain.trimmed.isEmpty {
            guard let host = context.domain, ActivityDomain.matches(host, rule: domain) else { return false }
        }
        if !titleContains.trimmed.isEmpty {
            guard let title = context.windowTitle,
                  title.range(of: titleContains.trimmed, options: .caseInsensitive) != nil else { return false }
        }
        return true
    }
}

extension ActivityContext {
    nonisolated func matchesApplication(_ value: String) -> Bool {
        let name = value.trimmed
        guard !name.isEmpty else { return false }
        if name.caseInsensitiveCompare(bundleID) == .orderedSame
            || name.caseInsensitiveCompare(appName) == .orderedSame { return true }
        // Nomes usuais podem ser diferentes do nome localizado retornado pelo macOS.
        switch name.lowercased() {
        case "vs code", "visual studio code": return bundleID.lowercased() == "com.microsoft.vscode"
        case "chrome": return bundleID.lowercased() == "com.google.chrome"
        case "teams": return ["com.microsoft.teams", "com.microsoft.teams2"].contains(bundleID.lowercased())
        default: return false
        }
    }
}

nonisolated enum ActivityDomain {
    /// Aceita apenas o host, nunca uma URL, credencial, porta ou caminho.
    static func normalized(_ value: String) -> String? {
        var host = value.trimmed.lowercased()
        if host.hasSuffix(".") { host.removeLast() }
        guard !host.isEmpty, host.utf8.count <= 253 else { return nil }
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.allSatisfy({ label in
            !label.isEmpty && label.utf8.count <= 63 && label.first != "-" && label.last != "-"
                && label.utf8.allSatisfy { (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }
        }) else { return nil }
        return host
    }

    static func matches(_ host: String, rule: String) -> Bool {
        guard let host = normalized(host), let domain = normalized(rule) else { return false }
        return host == domain || (domain.contains(".") && host.hasSuffix("." + domain))
    }
}

private extension String {
    nonisolated var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
