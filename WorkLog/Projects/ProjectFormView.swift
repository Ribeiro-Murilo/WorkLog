import SwiftUI

struct ProjectFormView: View {
    @Environment(\.dependencies) private var dependencies
    @Environment(\.dismiss) private var dismiss

    let project: Project?
    var onSaved: (() -> Void)?

    @State private var viewModel: ProjectFormViewModel?

    var body: some View {
        NavigationStack {
            Form {
                if let viewModel {
                    Section("Informações básicas") {
                        TextField("Nome do projeto", text: Binding(get: { viewModel.name }, set: { viewModel.name = $0 }))
                        TextField("Cliente", text: Binding(get: { viewModel.client }, set: { viewModel.client = $0 }))
                        Picker("Moeda do projeto", selection: Binding(get: { viewModel.currency }, set: { viewModel.currency = $0 })) {
                            Text("Real (BRL)").tag(ProjectCurrency.brl)
                            Text("Dólar (USD)").tag(ProjectCurrency.usd)
                            Text("Euro (EUR)").tag(ProjectCurrency.eur)
                        }
                        .disabled(!viewModel.canChangeCurrency)
                        if !viewModel.canChangeCurrency {
                            Text("A moeda fica bloqueada enquanto o projeto tiver sessões.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        TextField("Valor por dia (\(viewModel.currency.rawValue))", text: Binding(get: { viewModel.dailyRateText }, set: { viewModel.dailyRateText = $0 }))
                    }

                    Section("Classificação") {
                        Picker("Categoria", selection: Binding(get: { viewModel.category }, set: { viewModel.category = $0 })) {
                            ForEach(ProjectCategory.allCases) { category in
                                Text(category.displayName).tag(category)
                            }
                        }
                        Picker("Status", selection: Binding(get: { viewModel.status }, set: { viewModel.status = $0 })) {
                            ForEach(ProjectStatus.allCases) { status in
                                Text(status.displayName).tag(status)
                            }
                        }
                        TextField("Tags (separadas por vírgula)", text: Binding(get: { viewModel.tagsText }, set: { viewModel.tagsText = $0 }))
                    }

                    Section("Descrição") {
                        TextEditor(text: Binding(get: { viewModel.descriptionText }, set: { viewModel.descriptionText = $0 }))
                            .frame(minHeight: 100)
                    }

                    ProjectIdentifiersEditor(identifiers: Binding(
                        get: { viewModel.identifiers },
                        set: { viewModel.identifiers = $0 }
                    ))

                    if let errorMessage = viewModel.errorMessage {
                        Text(errorMessage)
                            .foregroundStyle(.red)
                            .font(.callout)
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle((viewModel?.isEditing ?? (project != nil)) ? "Editar Projeto" : "Novo Projeto")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salvar") {
                        guard let viewModel else { return }
                        let complete = viewModel.save()
                        if viewModel.didPersistProject { onSaved?() }
                        if complete { dismiss() }
                    }
                }
            }
            .frame(minWidth: 460, minHeight: 500)
            .task {
                if viewModel == nil {
                    let monitor = dependencies.activityMonitor
                    viewModel = ProjectFormViewModel(
                        repository: dependencies.projectRepository,
                        editing: project,
                        identifiers: project.map { monitor.identifiers(for: $0.id) } ?? ProjectIdentifiers()
                    ) { links, projectID in
                        try monitor.setIdentifiers(links, for: projectID)
                    }
                }
            }
        }
    }
}
