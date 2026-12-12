import SwiftUI
import UniformTypeIdentifiers

/// Conteúdo da seção de regras. Uma edição parcial nunca entra em vigor.
struct ActivityRulesEditor: View {
    @Binding var rules: [ActivityRule]
    @State private var draft: ActivityRule?
    @State private var removal: ActivityRule?

    var body: some View {
        ForEach(rules) { rule in
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text(rule.filtersDescription)
                        .lineLimit(1)
                        .help(rule.filtersDescription)
                    Text(rule.rating == .ignored ? rule.rating.title : "\(rule.category.title) · \(rule.rating.title)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Editar…") { draft = rule }
                Button(role: .destructive) {
                    removal = rule
                } label: {
                    Label("Remover regra", systemImage: "trash")
                }
                .labelStyle(.iconOnly)
                .help("Remover regra")
            }
        }
        Button("Adicionar regra…", systemImage: "plus") { draft = ActivityRule() }
            .confirmationDialog("Remover regra?", isPresented: Binding(
                get: { removal != nil }, set: { if !$0 { removal = nil } }
            ), presenting: removal) { rule in
                Button("Remover", role: .destructive) { rules.removeAll { $0.id == rule.id } }
                Button("Cancelar", role: .cancel) {}
            } message: { rule in
                Text(rule.rating == .ignored
                     ? "O WorkLog poderá voltar a registrar atividades de \(rule.filtersDescription)."
                     : "A regra de \(rule.filtersDescription) deixará de ser aplicada.")
            }
            .sheet(item: $draft) { rule in
                ActivityRuleForm(rule: rule) { saved in
                    if let index = rules.firstIndex(where: { $0.id == saved.id }) {
                        rules[index] = saved
                    } else {
                        rules.append(saved)
                    }
                }
            }
        Text("Ignorar tem prioridade. Entre regras compatíveis, vale a mais específica. Em caso de empate, vale a última da lista.")
            .font(.caption)
            .foregroundStyle(.secondary)
    }
}

private struct ActivityRuleForm: View {
    @Environment(\.dismiss) private var dismiss
    @State var rule: ActivityRule
    var onSave: (ActivityRule) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        TextField("Aplicativo", text: Binding(
                            get: { rule.appName.isEmpty ? rule.bundleID : rule.appName },
                            set: { rule.appName = $0; rule.bundleID = "" }
                        ), prompt: Text("Nome ou identificador"))
                        ActivityApplicationPicker { name, id in
                            rule.appName = name
                            rule.bundleID = id
                        }
                    }
                    TextField("Domínio", text: $rule.domain, prompt: Text("youtube.com"))
                    TextField("Título contém", text: $rule.titleContains, prompt: Text("Aula de Swift"))
                    if !rule.domain.isEmpty {
                        Text(rule.domainHint)
                            .foregroundStyle(rule.validDomain == nil ? Color.red : Color.secondary)
                            .font(.caption)
                    }
                } header: {
                    Text("Filtros")
                } footer: {
                    Text("Preencha ao menos um filtro. Todos os filtros preenchidos precisam corresponder.")
                }
                Section("Classificação") {
                    Picker("Categoria", selection: $rule.category) {
                        ForEach(ActivityCategory.allCases) { Text($0.title).tag($0) }
                    }
                    .disabled(rule.rating == .ignored)
                    Picker("Produtividade", selection: $rule.rating) {
                        ForEach(ActivityRating.allCases) { Text($0.title).tag($0) }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Regra de atividade")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancelar") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Salvar") {
                        guard let saved = rule.validated else { return }
                        onSave(saved)
                        dismiss()
                    }
                    .disabled(rule.validated == nil)
                }
            }
        }
        .frame(width: 480, height: 400)
    }
}

struct ActivityApplicationPicker: View {
    @State private var choosing = false
    @State private var failed = false
    let onPick: (String, String) -> Void

    var body: some View {
        Button("Escolher…") { choosing = true }
            .fileImporter(isPresented: $choosing, allowedContentTypes: [.applicationBundle]) { result in
                do {
                    let url = try result.get()
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    guard let id = Bundle(url: url)?.bundleIdentifier else { failed = true; return }
                    onPick(url.deletingPathExtension().lastPathComponent, id)
                } catch {
                    failed = true
                }
            }
            .alert("Não foi possível identificar o aplicativo.", isPresented: $failed) {}
    }
}

private extension ActivityRule {
    var filtersDescription: String {
        [appName.isEmpty ? bundleID : appName, domain, titleContains.isEmpty ? "" : "“\(titleContains)”"]
            .filter { !$0.isEmpty }.joined(separator: " · ")
    }

    var validDomain: String? { ActivityDomain.normalized(domain) }

    var domainHint: String {
        if validDomain == nil { return "Use apenas o domínio, sem https://, caminho ou porta." }
        if rating == .ignored { return "Os acessos que corresponderem a todos os filtros serão descartados." }
        return "Esta regra autoriza o registro do domínio e de seus subdomínios quando disponíveis."
    }

    var validated: Self? {
        guard specificity > 0, domain.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || validDomain != nil else {
            return nil
        }
        return Self(
            id: id, bundleID: bundleID.trimmingCharacters(in: .whitespacesAndNewlines),
            appName: appName.trimmingCharacters(in: .whitespacesAndNewlines), domain: validDomain ?? "",
            titleContains: titleContains.trimmingCharacters(in: .whitespacesAndNewlines),
            category: category, rating: rating
        )
    }
}
