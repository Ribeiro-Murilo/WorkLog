import AppKit
import SwiftUI

/// Ações explícitas, sem atalho de teclado global nem mudança de foco ao aparecer.
struct NotchSuggestionView: View {
    let alert: ActivitySuggestion
    let monitor: ActivityMonitorService
    let timer: TimerServiceProtocol

    private var since: String {
        alert.since.formatted(date: Calendar.current.isDateInToday(alert.since) ? .omitted : .abbreviated,
                              time: .shortened)
    }

    private var title: String {
        switch alert.kind {
        case .switchProject: "Você mudou de projeto?"
        case .start: "Iniciar o cronômetro?"
        case .pause: "Fazer uma pausa?"
        case .resume: "Retomar o trabalho?"
        }
    }

    private var detail: String {
        let project = monitor.assistant.projectName
        switch alert.kind {
        case .switchProject: return "Detectamos atividade em \(project) desde \(since)."
        case .start: return "Você está em \(project) desde \(since), sem apontamento."
        case .pause: return "Você está em \(alert.domain ?? alert.appName) desde \(since). O cronômetro continua ativo."
        case .resume: return "Você voltou a \(project). A contagem será retomada a partir de agora."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 13) {
            HStack(spacing: 8) {
                if let project = timer.activeProject {
                    Circle().fill(NotchPanelStyle.projectColor(project.id)).frame(width: 9, height: 9)
                    Text(project.activityLabel).lineLimit(1).fontWeight(.medium).help(project.activityLabel)
                    Spacer()
                    Text(timer.elapsed.formattedClock(showSeconds: true)).monospacedDigit()
                } else {
                    Label("WorkLog", systemImage: "timer").fontWeight(.medium)
                    Spacer()
                    Text(alert.kind == .resume ? "Em pausa" : "Sem cronômetro")
                        .foregroundStyle(NotchPanelStyle.secondary)
                }
            }
            .font(.system(size: 13))
            Rectangle().fill(NotchPanelStyle.divider).frame(height: 1)
            VStack(alignment: .leading, spacing: 5) {
                Text(title).font(.system(size: 17, weight: .semibold))
                Text(detail).font(.system(size: 13)).foregroundStyle(NotchPanelStyle.secondary)
                    .lineLimit(3).fixedSize(horizontal: false, vertical: true).help(detail)
            }
            if let error = monitor.assistant.errorMessage {
                Label(error, systemImage: "exclamationmark.circle")
                    .font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
            actions.font(.system(size: 12, weight: .medium))
            HStack {
                Button(alert.kind == .switchProject || alert.kind == .pause ? "Continuar aqui" : "Ignorar") {
                    monitor.assistant.dismiss(alert)
                }
                Spacer()
                Button("Lembrar mais tarde") { monitor.assistant.dismiss(alert, remindSoon: true) }
            }
            .buttonStyle(.plain)
            .font(.system(size: 12))
            .foregroundStyle(NotchPanelStyle.secondary)
        }
        .foregroundStyle(.white)
        .padding(16)
        .frame(width: NotchPanelMetrics.contentWidth)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var actions: some View {
        switch alert.kind {
        case .start, .switchProject:
            let verb = alert.kind == .start ? "Iniciar" : "Trocar"
            HStack(spacing: 8) {
                if monitor.preferences.allowRetroactive {
                    action("\(verb) desde \(since)", retroactive: true, prominent: alert.prefersRetroactive)
                }
                action("\(verb) agora", prominent: !alert.prefersRetroactive)
            }
        case .pause:
            action("Pausar cronômetro", prominent: true)
        case .resume:
            action("Retomar projeto", prominent: true)
        }
    }

    private func action(_ label: String, retroactive: Bool = false, prominent: Bool) -> some View {
        Button {
            // A confirmação pode falhar se uma edição/ciclo mudou. O assistente mantém o motivo visível.
            try? monitor.accept(alert, retroactive: retroactive)
        } label: {
            Text(label).multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.85)
        }
        .buttonStyle(NotchPanelButtonStyle(prominent: prominent))
    }
}

/// Alternativa junto à barra de menu quando não há recorte físico ou o usuário prefere esse modo.
@MainActor
final class ActivitySuggestionPanel: NSPanel {
    private final class ClickableHost: NSHostingView<AnyView> {
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    }

    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(content: NotchSuggestionView) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .canJoinAllApplications]
        let card = content
            .background(.black, in: RoundedRectangle(cornerRadius: 18))
            .environment(\.colorScheme, .dark)
            .onGeometryChange(for: CGSize.self) { $0.size } action: { [weak self] size in
                self?.position(size: size)
            }
        let host = ClickableHost(rootView: AnyView(card))
        contentView = host
        position(size: host.fittingSize)
    }

    private func position(size: CGSize) {
        guard size.width > 0, size.height > 0, let screen = NSScreen.main ?? NSScreen.screens.first else { return }
        let frame = NSRect(x: screen.visibleFrame.maxX - size.width - 14,
                           y: screen.visibleFrame.maxY - size.height - 10, width: size.width, height: size.height)
        if frame != self.frame { setFrame(frame, display: true) }
    }
}
