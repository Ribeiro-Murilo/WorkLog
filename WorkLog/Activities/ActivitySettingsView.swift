import AppKit
import SwiftUI

struct ActivitySettingsView: View {
    var onApply: (() -> Void)?
    @Environment(\.dependencies) private var dependencies
    @Environment(\.scenePhase) private var scenePhase
    @State private var draft = ActivityPreferences()
    @State private var tab = Tab.collection
    @State private var trusted = false
    @State private var error: String?
    @State private var confirmClear = false
    @State private var confirmRetention = false
    @State private var message: String?

    private enum Tab: String, CaseIterable {
        case collection = "Monitoramento"
        case rules = "Classificação"
        case suggestions = "Alertas"
        case privacy = "Privacidade"
    }

    private var monitor: ActivityMonitorService { dependencies.activityMonitor }

    var body: some View {
        VStack(spacing: 0) {
            Picker("Seção", selection: $tab) {
                ForEach(Tab.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().padding(.horizontal, 18).padding(.top, 14)
            Form {
                switch tab {
                case .collection: collection
                case .rules:
                    Section {
                        ActivityRulesEditor(rules: $draft.rules)
                    } header: { Text("Regras locais") }
                    footer: {
                        Text("Use Ignorado para excluir um aplicativo. Regras novas só afetam atividades futuras.")
                    }
                case .suggestions: suggestions
                case .privacy: privacy
                }
            }
            .formStyle(.grouped)
            Divider()
            HStack {
                if let error = error ?? monitor.lastError {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
                        .font(.caption).fixedSize(horizontal: false, vertical: true)
                } else if draft != monitor.preferences {
                    Text("Alterações pendentes").font(.caption).foregroundStyle(.secondary)
                } else if let message {
                    Label(message, systemImage: "checkmark.circle").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if draft != monitor.preferences {
                    Button("Desfazer") { draft = monitor.preferences; error = nil; message = nil }
                }
                Button("Aplicar") {
                    if draft.retentionDays < monitor.preferences.retentionDays { confirmRetention = true }
                    else { apply() }
                }
                .buttonStyle(.borderedProminent)
                .disabled(draft == monitor.preferences)
            }
            .padding(14)
        }
        .onAppear { draft = monitor.preferences; trusted = WindowContextService.isTrusted }
        .onChange(of: scenePhase) { trusted = WindowContextService.isTrusted }
        .onChange(of: monitor.preferences) { previous, next in
            if draft == previous { draft = next }
        }
        .alert("Apagar o histórico de atividades deste Mac?", isPresented: $confirmClear) {
            Button("Cancelar", role: .cancel) {}
            Button("Apagar histórico", role: .destructive) {
                do { try monitor.clearHistory(); error = nil; message = "Histórico apagado" }
                catch { self.error = error.localizedDescription }
            }
        } message: {
            Text("As atividades coletadas serão apagadas permanentemente. Sessões, projetos, faturas e regras serão mantidos.")
        }
        .alert("Reduzir o histórico para \(draft.retentionDays) dias?", isPresented: $confirmRetention) {
            Button("Cancelar", role: .cancel) {}
            Button("Aplicar e apagar dados antigos", role: .destructive) { apply() }
        } message: {
            Text("Os intervalos mais antigos serão apagados deste Mac. Os apontamentos não serão alterados.")
        }
    }

    @ViewBuilder
    private var collection: some View {
        Section {
            Picker("Modo", selection: $draft.mode) {
                ForEach(ActivityMode.allCases) { Text($0.title).tag($0) }
            }
            Text(modeHint).foregroundStyle(.secondary).font(.callout)
            if monitor.mode != .disabled {
                if let until = monitor.pausedUntil {
                    LabeledContent("Em pausa até \(until.formatted(date: .omitted, time: .shortened))") {
                        Button("Retomar coleta") { monitor.resume() }
                    }
                } else {
                    LabeledContent("Coleta ativa") { ActivityPauseMenu(monitor: monitor) }
                }
            }
        } footer: {
            Text("O histórico fica neste Mac e identifica o usuário da sessão e o computador. A coleta independe do cronômetro.")
        }

        Section {
            Toggle("Identificar a janela em foco", isOn: $draft.readWindows)
            if draft.readWindows {
                LabeledContent("Acessibilidade") {
                    if trusted {
                        Label("Autorizada", systemImage: "checkmark.circle").foregroundStyle(.green)
                    } else {
                        Button("Solicitar acesso…") {
                            WindowContextService.requestAccess()
                            trusted = WindowContextService.isTrusted
                        }
                        Button("Verificar") { trusted = WindowContextService.isTrusted }
                    }
                }
            }
            Picker("Parar a coleta após inatividade", selection: $draft.idleMinutes) {
                ForEach([1, 2, 5, 10, 15, 30, 60], id: \.self) { Text("\($0) min").tag($0) }
            }
        } footer: {
            Text("Sem Acessibilidade, o WorkLog acompanha apenas o aplicativo. Configure os vínculos em Editar projeto. Mídia e entretenimento com saída de áudio no processo em foco continuam contando sem interação.")
        }
    }

    private var modeHint: String {
        switch draft.mode {
        case .disabled: "Nenhuma nova atividade será registrada."
        case .observer: "Registra somente o aplicativo em primeiro plano e mostra estatísticas, sem alertas."
        case .assistant: "Também sugere ajustes pelo notch ou pela barra de menu. Cada mudança no cronômetro exige um clique seu."
        }
    }

    @ViewBuilder
    private var suggestions: some View {
        Section {
            seconds("Sugerir troca de projeto", value: $draft.switchSeconds)
            seconds("Sugerir início ou retomada", value: $draft.startSeconds)
            seconds("Sugerir pausa por uso improdutivo", value: $draft.pauseSeconds)
            Stepper("Repetir após \(draft.repeatMinutes) min", value: $draft.repeatMinutes, in: 1...180)
            Stepper("Exibir alerta por \(draft.displaySeconds) s", value: $draft.displaySeconds, in: 5...120, step: 5)
            Toggle("Oferecer início e troca retroativos", isOn: $draft.allowRetroactive)
        } header: { Text("Modo Assistente") }
        footer: {
            Text("Com alta confiança, o horário detectado aparece em destaque. Você também pode escolher o momento atual ou ignorar o alerta.")
        }
    }

    private func seconds(_ title: String, value: Binding<Int>) -> some View {
        Stepper("\(title) após \(value.wrappedValue) s", value: value, in: 5...3_600, step: 5)
    }

    @ViewBuilder
    private var privacy: some View {
        Section {
            domains("Domínios autorizados", prompt: "github.com, youtube.com", values: $draft.allowedDomains)
            domains("Sites privados", prompt: "banco.exemplo.com", values: $draft.privateDomains)
        } header: { Text("Navegação") }
        footer: {
            Text("Separe por vírgulas. Só ficam no histórico os domínios autorizados aqui, em regras ou nos vínculos de projetos. Sites privados têm prioridade. Com exclusões, o WorkLog ignora navegadores reconhecidos quando não consegue verificar o site.")
        }
        Section {
            Stepper("Manter histórico por \(draft.retentionDays) dias", value: $draft.retentionDays, in: 1...365)
            Button("Apagar histórico de atividades…", role: .destructive) { confirmClear = true }
        } header: { Text("Armazenamento local") }
        footer: {
            Text("O WorkLog descarta títulos, caminhos observados e URLs após identificar o contexto. Não grava telas, teclas, áudio ou conteúdo de documentos. O histórico não entra no backup nem na sincronização do WorkLog.")
        }
    }

    private func domains(_ title: String, prompt: String, values: Binding<[String]>) -> some View {
        TextField(title, text: Binding(
            get: { values.wrappedValue.joined(separator: ",") },
            set: { values.wrappedValue = $0.components(separatedBy: ",") }
        ), prompt: Text(prompt), axis: .vertical)
        .lineLimit(1...4)
        .autocorrectionDisabled()
    }

    private func apply() {
        do {
            try monitor.configure(draft)
            draft = monitor.preferences
            error = nil
            message = "Configurações salvas"
            onApply?()
        } catch { self.error = error.localizedDescription }
    }
}

struct ActivityPauseMenu: View {
    let monitor: ActivityMonitorService
    var body: some View {
        Menu("Pausar monitoramento") {
            Button("Por 15 minutos") { monitor.pause(for: 15 * 60) }
            Button("Por 1 hora") { monitor.pause(for: 60 * 60) }
            Button("Por 4 horas") { monitor.pause(for: 4 * 60 * 60) }
        }
    }
}
