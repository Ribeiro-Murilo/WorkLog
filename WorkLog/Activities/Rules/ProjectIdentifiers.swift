import Foundation

/// Configuração deste Mac. Não faz parte do modelo de projeto compartilhado.
nonisolated struct ProjectIdentifiers: Codable, Equatable {
    var directories: [String] = []
    var repositories: [String] = []
    var workspaces: [String] = []
    var domains: [String] = []
    var keywords: [String] = []
    var applications: [String] = []

    var isEmpty: Bool { self == ProjectIdentifiers() }

    func validated() throws -> Self {
        let folders = cleaned(directories)
        guard folders.allSatisfy({ Self.absolutePath($0) != nil }) else { throw InputError.directory }
        let repos = try cleaned(repositories).map {
            guard let slug = Self.repositorySlug($0) else { throw InputError.repository }
            return slug
        }
        let hosts = try cleaned(domains).map {
            guard let host = ActivityDomain.normalized($0) else { throw InputError.domain }
            return host
        }
        return Self(
            directories: folders, repositories: cleaned(repos), workspaces: cleaned(workspaces),
            domains: cleaned(hosts), keywords: cleaned(keywords), applications: cleaned(applications)
        )
    }

    /// Normalização puramente lexical. Não abre diretórios nem resolve links simbólicos.
    static func absolutePath(_ value: String) -> String? {
        let path = value.hasPrefix("~/") ? NSHomeDirectory() + value.dropFirst() : value
        guard path.hasPrefix("/") else { return nil }
        var parts: [Substring] = []
        for component in path.split(separator: "/") {
            switch component {
            case ".": continue
            case "..":
                guard !parts.isEmpty else { return nil }
                parts.removeLast()
            default: parts.append(component)
            }
        }
        guard !parts.isEmpty else { return nil }
        return "/" + parts.joined(separator: "/")
    }

    static func repositorySlug(_ value: String) -> String? {
        var slug = value.lowercased()
        if slug.hasSuffix(".git") { slug.removeLast(4) }
        let parts = slug.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count >= 2, parts.allSatisfy({ part in
            !part.isEmpty && part != "." && part != ".."
                && part.allSatisfy { $0.isLetter || $0.isNumber || "-_.".contains($0) }
        }) else { return nil }
        return slug
    }

    private func cleaned(_ values: [String]) -> [String] {
        var seen: Set<String> = []
        return values.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    private enum InputError: LocalizedError {
        case directory, repository, domain

        var errorDescription: String? {
            switch self {
            case .directory: "Escolha uma pasta ou informe um caminho completo, como ~/Projetos/WorkLog."
            case .repository: "Informe o repositório no formato organização/projeto, sem a URL."
            case .domain: "Informe apenas o domínio, como exemplo.com.br, sem endereço completo ou caminho."
            }
        }
    }
}
