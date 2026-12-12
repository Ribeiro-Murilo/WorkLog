import Foundation
import Testing
@testable import WorkLog

@MainActor
struct ActivityRulesTests {
    private let worklog = UUID()
    private let other = UUID()

    private func context(
        _ bundleID: String = "com.microsoft.VSCode", name: String = "Code",
        title: String? = nil, path: String? = nil, domain: String? = nil,
        workspace: String? = nil, repository: String? = nil
    ) -> ActivityContext {
        ActivityContext(
            bundleID: bundleID, appName: name, windowTitle: title, documentPath: path,
            domain: domain, workspace: workspace, repository: repository
        )
    }

    @Test func classifiesAppsAndAuthorizedDomainsLocally() {
        let cases: [(ActivityContext, ActivityCategory, ActivityRating)] = [
            (context(), .development, .productive),
            (context("com.openai.codex", name: "Codex"), .ai, .productive),
            (context("net.whatsapp.WhatsApp", name: "WhatsApp"), .communication, .neutral),
            (context("com.microsoft.teams2", name: "Teams"), .communication, .productive),
            (context("com.google.Chrome", name: "Chrome", domain: "www.Netflix.com."), .entertainment, .unproductive),
            (context("com.apple.Safari", name: "Safari", domain: "github.com"), .development, .productive),
            (context("com.apple.Safari", name: "Safari", domain: "youtu.be"), .media, .neutral),
            (context("com.apple.Safari", name: "Safari", title: "Netflix", domain: "notnetflix.com"), .browsing, .neutral),
            (context("com.example.unknown", name: "Unknown"), .other, .unclassified)
        ]
        for (context, category, rating) in cases {
            let result = ActivityClassificationService.classify(context, rules: [])
            #expect(result.category == category)
            #expect(result.rating == rating)
        }
    }

    @Test func appliesSpecificRulesBeforeAppFallbackAndIgnoresEmptyRules() {
        let lesson = context("com.google.Chrome", name: "Chrome", title: "Curso de SWIFT", domain: "www.youtube.com")
        let rules = [
            ActivityRule(domain: "youtube.com", titleContains: "swift", category: .development, rating: .productive),
            ActivityRule(domain: "youtube.com", category: .media, rating: .neutral),
            ActivityRule(bundleID: "com.google.Chrome", category: .browsing, rating: .unproductive),
            ActivityRule(titleContains: "  ", rating: .ignored)
        ]
        #expect(ActivityClassificationService.classify(lesson, rules: rules).rating == .productive)
        let video = context("com.google.Chrome", name: "Chrome", title: "Teaser", domain: "youtube.com")
        #expect(ActivityClassificationService.classify(video, rules: rules).rating == .neutral)
        let other = context("com.google.Chrome", name: "Chrome", title: "Swift", domain: "example.org")
        #expect(ActivityClassificationService.classify(other, rules: rules).rating == .unproductive)
    }

    @Test func ignoreWinsAndDoesNotOverreachOtherAppsOrDomains() {
        let chrome = context("com.google.Chrome", name: "Chrome", title: "Trabalho", domain: "example.org")
        let rules = [
            ActivityRule(appName: "chrome", rating: .ignored),
            ActivityRule(bundleID: "com.google.Chrome", titleContains: "Trabalho", category: .development, rating: .productive)
        ]
        #expect(ActivityClassificationService.ignoresApplication(chrome, rules: rules))
        #expect(ActivityClassificationService.classify(chrome, rules: rules).rating == .ignored)
        let siteRule = ActivityRule(domain: "example.org", rating: .ignored)
        #expect(!ActivityClassificationService.ignoresApplication(chrome, rules: [siteRule]))
        #expect(ActivityClassificationService.classify(chrome, rules: [siteRule]).rating == .ignored)
        #expect(!ActivityClassificationService.ignoresApplication(context(), rules: rules))
    }

    @Test func domainsRejectURLsAndOnlyMatchLabelBoundaries() {
        #expect(ActivityDomain.normalized(" GitHub.Com. ") == "github.com")
        #expect(ActivityDomain.matches("docs.github.com", rule: "github.com"))
        for host in ["notgithub.com", "github.com.evil.net", "https://github.com/path", "user@github.com", "..github.com"] {
            #expect(!ActivityDomain.matches(host, rule: "github.com"))
        }
        #expect(ActivityDomain.normalized("github.com?token=abc") == nil)
        #expect(ActivityDomain.normalized("") == nil)
        #expect(!ActivityDomain.matches("github.com", rule: "com"))
        #expect(ActivityDomain.matches("localhost", rule: "localhost"))
    }

    @Test func detectsDifferentFoldersAndRejectsNeighboringPaths() {
        let links = [worklog: ProjectIdentifiers(directories: ["~/Repos/WorkLog", "~/Trees/atividade"])]
        for path in ["~/Repos/WorkLog", NSHomeDirectory() + "/Repos/WorkLog/App.swift", "~/Trees/atividade/Sources"] {
            let result = ProjectDetectionService.detect(context(path: path), identifiers: links)
            #expect(result.projectID == worklog)
            #expect(result.confidence == .veryHigh)
        }
        for path in ["~/Repos/WorkLog2", "~/Repos/WorkLog/../Other/File.swift", "WorkLog"] {
            #expect(ProjectDetectionService.detect(context(path: path), identifiers: links).projectID == nil)
        }
    }

    @Test func repositoryWorkspaceAndDomainUseDistinctConfidenceLevels() {
        let links = [worklog: ProjectIdentifiers(
            repositories: ["Ribeiro-Murilo/WorkLog"], workspaces: ["WorkLog"], domains: ["worklog.local"]
        )]
        for source in [context(repository: "ribeiro-murilo/worklog.git"), context(workspace: "WorkLog")] {
            let result = ProjectDetectionService.detect(source, identifiers: links)
            #expect(result.projectID == worklog)
            #expect(result.confidence == .veryHigh)
        }
        let domainResult = ProjectDetectionService.detect(context(domain: "app.worklog.local"), identifiers: links)
        #expect(domainResult.projectID == worklog)
        #expect(domainResult.confidence == .high)
        #expect(ProjectDetectionService.detect(context(domain: "notworklog.local"), identifiers: links).projectID == nil)
    }

    @Test func editorWindowWorkspaceIsOnlyTitleEvidence() {
        let links = [worklog: ProjectIdentifiers(workspaces: ["WorkLog"])]
        for title in [
            "App.swift — WorkLog", "App.swift — WorkLog — Visual Studio Code",
            "main.swift - WorkLog - Visual Studio Code", "App.swift — WorkLog — Visual Studio Code - Insiders"
        ] {
            let result = ProjectDetectionService.detect(context(title: title), identifiers: links)
            #expect(result.projectID == worklog)
            #expect(result.confidence == .medium)
        }
        let unrelated = context(title: "WorkLog — Other Project — Visual Studio Code")
        #expect(ProjectDetectionService.detect(unrelated, identifiers: links).projectID == nil)
        let browser = context("com.apple.Safari", name: "Safari", title: "App.swift — WorkLog")
        #expect(ProjectDetectionService.detect(browser, identifiers: links).projectID == nil)
    }

    @Test func applicationAloneNeverIdentifiesAndLimitsTitleEvidence() {
        let links = [worklog: ProjectIdentifiers(keywords: ["BRB"], applications: ["com.microsoft.VSCode"])]
        #expect(ProjectDetectionService.detect(context(), identifiers: links).projectID == nil)
        #expect(ProjectDetectionService.detect(context(title: "ABRBZ"), identifiers: links).projectID == nil)
        #expect(ProjectDetectionService.detect(context(title: "Site — BRB"), identifiers: links).projectID == worklog)
        let chat = context("net.whatsapp.WhatsApp", name: "WhatsApp", title: "Projeto BRB")
        #expect(ProjectDetectionService.detect(chat, identifiers: links).projectID == nil)
    }

    @Test func selectedApplicationIsMatchedByBundleEvenWhenItHasARenamedCopy() {
        let rule = ActivityRule(bundleID: "com.example.editor", appName: "Editor", rating: .ignored)
        let renamed = context("com.example.editor", name: "Meu Editor")
        let impostor = context("com.example.unrelated", name: "Editor")
        #expect(ActivityClassificationService.ignoresApplication(renamed, rules: [rule]))
        #expect(!ActivityClassificationService.ignoresApplication(impostor, rules: [rule]))
        let typed = ActivityRule(appName: "VS Code", rating: .ignored)
        #expect(ActivityClassificationService.ignoresApplication(context(), rules: [typed]))
        #expect(!ActivityClassificationService.ignoresApplication(impostor, rules: [typed]))
    }

    @Test func ambiguousSignalsStayUnassignedAndStrongerEvidenceWins() {
        let links = [
            worklog: ProjectIdentifiers(directories: ["/tmp/A"], keywords: ["WorkLog"]),
            other: ProjectIdentifiers(workspaces: ["Other"], keywords: ["WorkLog"])
        ]
        let sameTitle = context(title: "WorkLog")
        #expect(ProjectDetectionService.detect(sameTitle, identifiers: links).projectID == nil)
        let resolved = context(title: "WorkLog", path: "/tmp/A/project.swift")
        #expect(ProjectDetectionService.detect(resolved, identifiers: links).projectID == worklog)
        let conflict = context(path: "/tmp/A/project.swift", workspace: "Other")
        #expect(ProjectDetectionService.detect(conflict, identifiers: links).projectID == nil)
    }

    @Test func projectLinksValidateAndNeverSaveFullSiteAddresses() throws {
        let links = ProjectIdentifiers(
            directories: ["~/Repos/A", " ~/Repos/A "], repositories: ["Group/Repo.git"],
            domains: [" Docs.Example.org ", "docs.example.org."], keywords: [" ", "Equipe "]
        )
        let saved = try links.validated()
        #expect(saved.directories == ["~/Repos/A"])
        #expect(saved.repositories == ["group/repo"])
        #expect(saved.domains == ["docs.example.org"])
        #expect(saved.keywords == ["Equipe"])
        #expect(throws: (any Error).self) { try ProjectIdentifiers(directories: ["/"]).validated() }
        #expect(throws: (any Error).self) { try ProjectIdentifiers(domains: ["https://example.org/private"]).validated() }
        #expect(throws: (any Error).self) { try ProjectIdentifiers(repositories: ["https://github.com/Org/Repo"]).validated() }
    }

    @Test func projectCreationCanRetryLocalLinksWithoutCreatingADuplicate() throws {
        let repo = ProjectRepository(modelContext: makeInMemoryContext())
        var writes: [UUID] = []
        let form = ProjectFormViewModel(repository: repo) { links, id in
            writes.append(id)
            #expect(links.workspaces == ["WorkLog"])
            if writes.count == 1 { throw CocoaError(.fileWriteUnknown) }
        }
        form.name = "WorkLog"
        form.client = "Equipe"
        form.identifiers.workspaces = ["WorkLog"]
        #expect(!form.save())
        #expect(form.errorMessage != nil)
        #expect(form.didPersistProject)
        let created = try #require(form.editingProject)
        #expect(form.save())
        #expect(writes == [created.id, created.id])
        #expect(try repo.fetchAll(includeArchived: true).count == 1)

        var deleted: UUID?
        let edit = ProjectFormViewModel(repository: repo, editing: created, identifiers: form.identifiers) { links, id in
            #expect(links.isEmpty)
            deleted = id
        }
        #expect(edit.save())
        #expect(deleted == nil)
        edit.identifiers = ProjectIdentifiers()
        #expect(edit.save())
        #expect(deleted == created.id)
    }
}
