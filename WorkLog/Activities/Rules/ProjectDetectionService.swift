import Foundation

nonisolated enum ProjectDetectionService {
    static func detect(
        _ context: ActivityContext,
        identifiers: [UUID: ProjectIdentifiers]
    ) -> (projectID: UUID?, confidence: ActivityConfidence) {
        var winner: UUID?
        var best = ActivityConfidence.none
        let path = context.documentPath.flatMap(ProjectIdentifiers.absolutePath)
        let repository = context.repository.flatMap(ProjectIdentifiers.repositorySlug)
        let editorWorkspace = workspaceInTitle(context)
        for (id, links) in identifiers {
            let confidence = confidence(
                context, links: links, path: path, repository: repository, editorWorkspace: editorWorkspace
            )
            if confidence > best {
                best = confidence
                winner = id
            } else if confidence == best {
                winner = nil
            }
        }
        // Um empate não pode ser decidido pela ordem de iteração do dicionário.
        guard let winner, best >= .medium else { return (nil, .none) }
        return (winner, best)
    }

    private static func confidence(
        _ context: ActivityContext, links: ProjectIdentifiers,
        path: String?, repository: String?, editorWorkspace: String?
    ) -> ActivityConfidence {
        if let path, links.directories.contains(where: { directory in
            guard let root = ProjectIdentifiers.absolutePath(directory) else { return false }
            return path == root || path.hasPrefix(root + "/")
        }) { return .veryHigh }

        if let repository, links.repositories.contains(where: { ProjectIdentifiers.repositorySlug($0) == repository }) {
            return .veryHigh
        }
        if matchesWorkspace(context.workspace, links: links) { return .veryHigh }
        if let host = context.domain, links.domains.contains(where: { ActivityDomain.matches(host, rule: $0) }) {
            return .high
        }

        // Aplicativos associados restringem os sinais do título. Sozinhos nunca atribuem tempo.
        guard links.applications.isEmpty || links.applications.contains(where: context.matchesApplication) else {
            return .none
        }
        if matchesWorkspace(editorWorkspace, links: links) { return .medium }
        if let title = context.windowTitle, links.keywords.contains(where: { hasKeyword($0, in: title) }) {
            return .medium
        }
        return .none
    }

    private static func matchesWorkspace(_ workspace: String?, links: ProjectIdentifiers) -> Bool {
        guard let workspace, !workspace.isEmpty else { return false }
        return links.workspaces.contains { $0.caseInsensitiveCompare(workspace) == .orderedSame }
    }

    /// O título de um editor é uma pista mais fraca que o workspace informado diretamente.
    private static func workspaceInTitle(_ context: ActivityContext) -> String? {
        guard let title = context.windowTitle else { return nil }
        var parts = title.replacingOccurrences(of: "Visual Studio Code - Insiders", with: "Visual Studio Code")
            .replacingOccurrences(of: " - ", with: " — ").components(separatedBy: " — ")
        guard parts.count >= 2, let suffix = parts.last else { return nil }
        if context.matchesApplication("com.apple.dt.Xcode") { return parts.first }
        let editors = ["Visual Studio Code", "Code", "Cursor", "Windsurf"]
        let ids = ["com.microsoft.VSCode", "com.microsoft.VSCodeInsiders", "com.todesktop.230313mzl4w4u92"]
        guard (editors + ids).contains(where: context.matchesApplication) else { return nil }
        // No macOS o nome do editor pode não fazer parte do título.
        if editors.contains(suffix) { parts.removeLast() }
        return parts.last
    }

    /// Evita, por exemplo, associar "BRB" a "ABRBZ". Termos compostos também são aceitos.
    private static func hasKeyword(_ keyword: String, in title: String) -> Bool {
        guard !keyword.isEmpty else { return false }
        var index = title.startIndex
        while index < title.endIndex,
              let range = title.range(of: keyword, options: .caseInsensitive, range: index..<title.endIndex) {
            guard !range.isEmpty else { return false }
            let left = range.lowerBound == title.startIndex || !title[title.index(before: range.lowerBound)].isWordCharacter
            let right = range.upperBound == title.endIndex || !title[range.upperBound].isWordCharacter
            if left && right { return true }
            index = range.upperBound
        }
        return false
    }
}

private extension Character {
    nonisolated var isWordCharacter: Bool { isLetter || isNumber }
}
