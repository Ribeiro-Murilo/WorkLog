import Foundation
import Observation

@MainActor
@Observable
final class ProjectFormViewModel {
    var name: String = ""
    var client: String = ""
    var dailyRateText: String = ""
    var currency: ProjectCurrency = .brl
    var category: ProjectCategory = .work
    var tagsText: String = ""
    var descriptionText: String = ""
    var status: ProjectStatus = .active
    var identifiers: ProjectIdentifiers
    var errorMessage: String?

    private(set) var editingProject: Project?
    private(set) var didPersistProject = false

    private let repository: ProjectRepositoryProtocol
    private let validationService: ValidationServiceProtocol
    private var savedIdentifiers: ProjectIdentifiers
    private let saveIdentifiers: (ProjectIdentifiers, UUID) throws -> Void

    var isEditing: Bool { editingProject != nil }
    var canChangeCurrency: Bool { editingProject?.canChangeCurrency ?? true }

    var tags: [String] {
        tagsText
            .split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    init(
        repository: ProjectRepositoryProtocol,
        validationService: ValidationServiceProtocol? = nil,
        editing project: Project? = nil,
        identifiers: ProjectIdentifiers = ProjectIdentifiers(),
        saveIdentifiers: @escaping (ProjectIdentifiers, UUID) throws -> Void
    ) {
        self.repository = repository
        self.validationService = validationService ?? ValidationService()
        self.identifiers = identifiers
        self.savedIdentifiers = identifiers
        self.saveIdentifiers = saveIdentifiers
        if let project {
            populate(from: project)
        }
    }

    func populate(from project: Project) {
        editingProject = project
        name = project.name
        client = project.client
        dailyRateText = "\(project.dailyRate)"
        currency = project.currency
        category = project.category
        tagsText = project.tags.joined(separator: ", ")
        descriptionText = project.descriptionText
        status = project.status
    }

    @discardableResult
    func save() -> Bool {
        didPersistProject = false
        errorMessage = nil
        let normalizedRateText = dailyRateText.replacingOccurrences(of: ",", with: ".")
        let rate = Decimal(string: normalizedRateText) ?? 0

        do {
            try validationService.validateProjectFields(name: name, client: client, dailyRate: rate)
            let links = try identifiers.validated()

            let isDuplicate = try repository.isDuplicate(
                name: name.trimmingCharacters(in: .whitespacesAndNewlines),
                client: client.trimmingCharacters(in: .whitespacesAndNewlines),
                excluding: editingProject?.id
            )
            guard !isDuplicate else { throw ValidationError.duplicateProject }

            if let project = editingProject {
                guard project.canChangeCurrency || project.currency == currency else {
                    throw ProjectRepositoryError.currencyLocked
                }
                project.name = name
                project.client = client
                project.dailyRate = rate
                project.category = category
                project.tags = tags
                project.descriptionText = descriptionText
                project.status = status
                try repository.update(project, currency: currency)
            } else {
                let project = Project(
                    name: name,
                    client: client,
                    dailyRate: rate,
                    currency: currency,
                    category: category,
                    tags: tags,
                    descriptionText: descriptionText,
                    status: status
                )
                try repository.insert(project)
                // Se o armazenamento local falhar, a nova tentativa reutiliza o mesmo projeto.
                editingProject = project
            }
            didPersistProject = true
            if let project = editingProject, links != savedIdentifiers {
                do {
                    try saveIdentifiers(links, project.id)
                    savedIdentifiers = links
                } catch {
                    errorMessage = "Projeto salvo. Não foi possível salvar os vínculos neste Mac. \(error.localizedDescription)"
                    return false
                }
            }
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }
}
