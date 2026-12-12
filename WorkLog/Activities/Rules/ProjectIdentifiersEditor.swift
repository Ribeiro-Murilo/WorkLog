import SwiftUI
import UniformTypeIdentifiers

struct ProjectIdentifiersEditor: View {
    @Binding var identifiers: ProjectIdentifiers
    @State private var adding = false

    var body: some View {
        Section {
            ForEach(LinkKind.allCases) { kind in
                ForEach(identifiers[keyPath: kind.field], id: \.self) { value in
                    LabeledContent(kind.rawValue) {
                        Text(value).lineLimit(1).truncationMode(.middle).help(value)
                        Button(role: .destructive) {
                            identifiers[keyPath: kind.field].removeAll { $0 == value }
                        } label: {
                            Label("Remover vínculo", systemImage: "minus.circle")
                        }
                        .buttonStyle(.borderless)
                        .labelStyle(.iconOnly)
                        .help("Remover vínculo")
                    }
                }
            }
            Button("Adicionar vínculo…", systemImage: "plus") { adding = true }
                .sheet(isPresented: $adding) { ProjectLinkForm(identifiers: $identifiers) }
        } header: {
            Text("Identificação automática")
        } footer: {
            Text("Vínculos opcionais, salvos apenas neste Mac. Você pode associar várias pastas ao mesmo projeto.")
        }
    }
}

private enum LinkKind: String, CaseIterable, Identifiable {
    case directory = "Pasta"
    case repository = "Repositório Git"
    case workspace = "Workspace"
    case domain = "Domínio"
    case keyword = "Palavra-chave"
    case application = "Aplicativo"

    var id: Self { self }

    var field: WritableKeyPath<ProjectIdentifiers, [String]> {
        switch self {
        case .directory: \.directories
        case .repository: \.repositories
        case .workspace: \.workspaces
        case .domain: \.domains
        case .keyword: \.keywords
        case .application: \.applications
        }
    }

    var example: String {
        switch self {
        case .directory: "~/Repositorios/WorkLog"
        case .repository: "organização/projeto"
        case .workspace: "WorkLog"
        case .domain: "exemplo.com.br"
        case .keyword: "WorkLog"
        case .application: "Visual Studio Code"
        }
    }

    var hint: String {
        switch self {
        case .directory: "Inclui os arquivos de subpastas quando a janela informa o caminho. Adicione cada worktree como outra pasta."
        case .repository: "Para reconhecer um repositório no navegador, autorize o site em Atividades. O WorkLog não lê arquivos do Git."
        case .workspace: "Use o nome exato do workspace. O WorkLog também reconhece o nome em títulos de editores compatíveis."
        case .domain: "Use um site exclusivo deste projeto. O vínculo autoriza o registro do domínio e de seus subdomínios quando disponíveis."
        case .keyword: "Procura a palavra ou expressão no título da janela em foco. O título original é descartado."
        case .application: "Limita a identificação por título aos aplicativos escolhidos. Um aplicativo sozinho não identifica o projeto."
        }
    }
}

private struct ProjectLinkForm: View {
    @Environment(\.dismiss) private var dismiss
    @Binding var identifiers: ProjectIdentifiers
    @State private var kind: LinkKind = .directory
    @State private var value = ""
    @State private var selectingFolder = false
    @State private var errorMessage: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Tipo", selection: $kind) {
                        ForEach(LinkKind.allCases) { Text($0.rawValue).tag($0) }
                    }
                    .onChange(of: kind) { value = ""; errorMessage = nil }
                    HStack {
                        TextField(kind.rawValue, text: $value, prompt: Text(kind.example))
                        if kind == .directory {
                            Button("Escolher…") { selectingFolder = true }
                                .fileImporter(isPresented: $selectingFolder, allowedContentTypes: [.folder]) { result in
                                    do { value = try result.get().path }
                                    catch { errorMessage = error.localizedDescription }
                                }
                        } else if kind == .application {
                            ActivityApplicationPicker { _, id in value = id }
                        }
                    }
                } footer: {
                    Text(kind.hint)
                }
                if let errorMessage { Text(errorMessage).foregroundStyle(.red) }
            }
            .formStyle(.grouped)
            .navigationTitle("Adicionar vínculo")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Adicionar") { addLink() }
                        .disabled(value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
        .frame(width: 460, height: 255)
    }

    private func addLink() {
        var draft = identifiers
        draft[keyPath: kind.field].append(value)
        do {
            let saved = try draft.validated()
            guard saved != identifiers else { errorMessage = "Este vínculo já existe."; return }
            identifiers = saved
            dismiss()
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}
