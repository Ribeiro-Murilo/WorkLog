import AppKit
import OSLog
import SwiftUI

/// View interna que apenas hospeda o conteúdo SwiftUI. A detecção de hover NÃO usa
/// `NSTrackingArea` desta view: como o painel muda de tamanho ao expandir, o
/// enter/exit do tracking dispararia em loop (flicker) sempre que o frame animado
/// deixasse o cursor momentaneamente de fora. A expansão é decidida por geometria
/// estável em `NotchWindowController.evaluateHover()`.
private final class NotchHoverView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// O primeiro clique precisa atravessar mesmo quando outro app ainda possui a janela
/// key. Sem isso, o clique usado para reativar o painel pode ser apenas consumido pelo
/// AppKit, sem chegar ao `Button` SwiftUI.
private final class NotchHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Painel borderless que ainda pode virar *key window*. Sem isto, `canBecomeKey`
/// retorna `false` (padrão para janelas borderless) e os controles SwiftUI dentro
/// do notch expandido não recebem cliques. `.nonactivatingPanel` continua evitando
/// que a app inteira seja ativada ao interagir.
private final class NotchPanel: NSPanel {
    var onMouseEvent: ((NSEvent, NSView?) -> Void)?

    override var canBecomeKey: Bool { true }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp:
            onMouseEvent?(event, contentView?.hitTest(event.locationInWindow))
        default:
            break
        }
        super.sendEvent(event)
    }
}

@MainActor
final class NotchWindowController: NSObject, NSWindowDelegate {
    private(set) var isExpanded = false
    var isPinned = false
    var hasSuggestion = false

    /// Tamanho da área expandida, ancorada no topo-centro do notch.
    private(set) var expandedSize = CGSize(width: NotchPanelMetrics.expandedWidth, height: 280)

    /// Largura extra desenhada à direita do notch quando colapsado (0 = só o recorte).
    /// Usada para acomodar o timer ao lado do notch. Ao mudar, reposiciona o painel
    /// caso ele esteja colapsado no momento.
    var collapsedTrailingWidth: CGFloat = 0 {
        didSet {
            guard oldValue != collapsedTrailingWidth, !isExpanded else { return }
            applyCollapsedFrame(animated: true)
        }
    }

    /// Conteúdo SwiftUI hospedado no painel. Recebe `isExpanded`, a largura física do
    /// notch e a altura física do notch a cada mudança de estado.
    var content: ((Bool, CGFloat, CGFloat) -> AnyView)? {
        didSet { refreshContent() }
    }

    private let panel: NSPanel
    private let hoverView: NotchHoverView
    private var hostingView: NSHostingView<AnyView>?
    /// NSScreen pode ser substituída pelo AppKit. Retemos apenas a identidade do
    /// monitor e buscamos sua instância atual a cada avaliação, inclusive no wake.
    private let screenResolver = NotchScreenResolver<NSScreen>(
        screens: { NSScreen.screens },
        identifier: { NotchGeometry.displayID(of: $0) },
        hasNotch: { NotchGeometry.hasNotch(on: $0) }
    )
    private var isPresented = false
    private var presentedDisplayID: UInt32?
    private var presentedNotchFrame: NSRect?
    private var presentedScreenFrame: NSRect?
    private var currentScreen: NSScreen? {
        isPresented ? screenResolver.resolve() : nil
    }
    /// Largura do recorte físico do notch da tela atual (independente da extensão).
    private var physicalNotchWidth: CGFloat = 0
    /// Altura do recorte físico do notch (usada para não desenhar conteúdo importante
    /// atrás da câmera, já que o painel expandido é ancorado no topo físico da tela).
    private var physicalNotchHeight: CGFloat = 0
    private var frameTransition = NotchFrameTransition()
    /// Poll de hover baseado na posição do mouse vs. zonas fixas (evita flicker).
    private var hoverPollTask: Task<Void, Never>?
    private let logger = Logger(subsystem: "RibeiroWorkes.WorkLog", category: "NotchInteraction")
    private var lastDiagnosticState: String?
    private var lastHoverUnavailableReason: String?

    override init() {
        let panel = NotchPanel(
            contentRect: .zero,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.level = .statusBar
        // O overlay deve acompanhar também os Spaces de tela cheia de OUTROS apps.
        panel.collectionBehavior = [
            .canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .canJoinAllApplications
        ]
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.ignoresMouseEvents = false
        panel.hidesOnDeactivate = false

        let hoverView = NotchHoverView(frame: .zero)
        hoverView.autoresizingMask = [.width, .height]
        panel.contentView = hoverView

        self.panel = panel
        self.hoverView = hoverView

        super.init()
        panel.delegate = self
        panel.onMouseEvent = { [weak self] event, hitView in
            guard let self else { return }
            self.prepareForMouseEvent(event)
            self.logMouseEvent(event, hitView: hitView)
        }
    }

    func present(on screen: NSScreen) {
        guard let notchFrame = NotchGeometry.notchFrame(on: screen) else { return }

        screenResolver.select(screen)
        if !isPresented { isExpanded = false }
        isPresented = true
        reconcileScreenGeometry(on: screen, notchFrame: notchFrame)
        logHoverRecoveryIfNeeded()

        panel.orderFrontRegardless()
        logger.notice("present screen=\(screen.localizedName, privacy: .public) frame=\(NSStringFromRect(self.panel.frame), privacy: .public) expanded=\(self.isExpanded)")
        startHoverPolling()
    }

    func dismiss() {
        hoverPollTask?.cancel()
        hoverPollTask = nil
        logger.notice("dismiss expanded=\(self.isExpanded) key=\(self.panel.isKeyWindow)")
        isPresented = false
        frameTransition.invalidate()
        screenResolver.reset()
        presentedDisplayID = nil
        presentedNotchFrame = nil
        presentedScreenFrame = nil
        lastHoverUnavailableReason = nil
        panel.orderOut(nil)
    }

    /// A altura vem do conteúdo intrínseco, incluindo a área segura da câmera.
    /// Não recria a rootView: isso reiniciaria a medição e o estado dos controles.
    func updateExpandedHeight(_ height: CGFloat) {
        guard height.isFinite, height > 0 else { return }
        let availableHeight = currentScreen.map { $0.frame.height } ?? ceil(height)
        let measuredHeight = min(ceil(height), availableHeight)
        guard abs(expandedSize.height - measuredHeight) >= 1 else { return }
        expandedSize.height = measuredHeight

        guard isExpanded, !frameTransition.isAnimating, let screen = currentScreen,
              let frame = expandedFrame(on: screen) else { return }
        panel.setFrame(frame, display: true)
        hoverView.frame = NSRect(origin: .zero, size: frame.size)
        layoutHostingView()
    }

    private func startHoverPolling() {
        hoverPollTask?.cancel()
        hoverPollTask = Task { [weak self] in
            while !Task.isCancelled {
                self?.evaluateHover()
                try? await Task.sleep(for: .milliseconds(80))
            }
        }
    }

    /// Decide expandir/colapsar comparando a posição do mouse com zonas fixas em
    /// coordenadas de tela. A histerese (enquanto expandido, o cursor pode estar na
    /// zona expandida OU na colapsada) mantém o badge do timer sempre dentro da área
    /// ativa, eliminando o loop de abre/fecha.
    private func evaluateHover() {
        guard isPresented else { return }
        guard let screen = currentScreen else {
            logHoverUnavailable(reason: "noCurrentNotchScreen")
            return
        }
        guard let notchFrame = NotchGeometry.notchFrame(on: screen) else {
            logHoverUnavailable(reason: "invalidNotchGeometry")
            return
        }

        reconcileScreenGeometry(on: screen, notchFrame: notchFrame)
        guard let collapsed = collapsedFrame(on: screen),
              let expanded = expandedFrame(on: screen) else {
            logHoverUnavailable(reason: "invalidNotchGeometry")
            return
        }
        logHoverRecoveryIfNeeded()

        let mouse = NSEvent.mouseLocation
        // A busca retém a janela enquanto recebe texto, sem capturar foco no hover.
        let isEditing = panel.isKeyWindow && panel.firstResponder is NSTextView
        let shouldExpand = NotchHoverPolicy.shouldExpand(
            isExpanded: isExpanded, isPinned: isPinned, isEditing: isEditing,
            containsExpanded: expanded.contains(mouse), containsCollapsed: collapsed.contains(mouse),
            hasSuggestion: hasSuggestion
        )

        logDiagnosticState(
            mouse: mouse,
            screen: screen,
            collapsed: collapsed,
            expanded: expanded,
            shouldExpand: shouldExpand
        )

        if shouldExpand != isExpanded {
            setExpanded(shouldExpand)
        }
    }

    /// Reconcilia somente quando a identidade/geometria muda. Reapresentações de
    /// wake não recolhem o painel nem interrompem uma animação na mesma tela.
    private func reconcileScreenGeometry(on screen: NSScreen, notchFrame: NSRect) {
        let displayID = NotchGeometry.displayID(of: screen)
        guard presentedDisplayID != displayID || presentedNotchFrame != notchFrame
                || presentedScreenFrame != screen.frame else { return }

        frameTransition.invalidate()
        presentedDisplayID = displayID
        presentedNotchFrame = notchFrame
        presentedScreenFrame = screen.frame
        physicalNotchWidth = notchFrame.width
        physicalNotchHeight = notchFrame.height
        expandedSize.height = min(expandedSize.height, screen.frame.height)

        let frame = isExpanded
            ? (expandedFrame(on: screen) ?? notchFrame)
            : (collapsedFrame(on: screen) ?? notchFrame)
        panel.setFrame(frame, display: true)
        hoverView.frame = NSRect(origin: .zero, size: frame.size)
        layoutHostingView()
        refreshContent()
        logger.notice("reconcileScreen screen=\(screen.localizedName, privacy: .public) frame=\(NSStringFromRect(frame), privacy: .public) expanded=\(self.isExpanded)")
    }

    private func logHoverUnavailable(reason: String) {
        guard lastHoverUnavailableReason != reason else { return }
        lastHoverUnavailableReason = reason
        logger.warning("hoverUnavailable reason=\(reason, privacy: .public) visible=\(self.panel.isVisible) expanded=\(self.isExpanded)")
    }

    private func logHoverRecoveryIfNeeded() {
        guard let reason = lastHoverUnavailableReason else { return }
        lastHoverUnavailableReason = nil
        logger.notice("hoverRecovered previousReason=\(reason, privacy: .public)")
    }

    /// Recupera o foco no próprio mouse-down, antes de o AppKit entregar o evento
    /// ao controle. O hover sozinho não deve disputar foco com outras janelas.
    private func prepareForMouseEvent(_ event: NSEvent) {
        guard event.type == .leftMouseDown || event.type == .rightMouseDown,
              isExpanded, panel.isVisible, !panel.isKeyWindow else { return }

        // Uma associação key inconsistente faz makeKeyAndOrderFront virar um no-op.
        // A ordenação libera a associação pelo ciclo de foco gerenciado pelo AppKit.
        if NSApp.keyWindow === panel {
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }

        logger.notice(
            "recoverKeyWindowOnMouseDown frame=\(NSStringFromRect(self.panel.frame), privacy: .public)"
        )
        panel.makeKeyAndOrderFront(nil)
    }

    private func setExpanded(_ expanded: Bool) {
        guard isExpanded != expanded, let screen = currentScreen else { return }

        isExpanded = expanded

        let targetFrame = expanded
            ? (expandedFrame(on: screen) ?? panel.frame)
            : (collapsedFrame(on: screen) ?? panel.frame)

        logger.notice(
            "transition expanded=\(expanded) keyBefore=\(self.panel.isKeyWindow) from=\(NSStringFromRect(self.panel.frame), privacy: .public) to=\(NSStringFromRect(targetFrame), privacy: .public)"
        )

        // Hover só apresenta o overlay no Space atual. O foco é solicitado no
        // mouse-down por prepareForMouseEvent, quando o usuário interage de fato.
        if expanded {
            panel.orderFrontRegardless()
        } else if panel.isKeyWindow || NSApp.keyWindow === panel {
            // resignKey() é um callback do AppKit, não uma API de transferência de
            // foco. Ordenar para fora libera tanto o estado local quanto a key
            // window da aplicação; reapresentar não torna o painel key novamente.
            panel.orderOut(nil)
            panel.orderFrontRegardless()
        }

        refreshContent()

        animateFrame(to: targetFrame, duration: 0.28)
    }

    /// Todas as animações, inclusive a largura do badge, concluem usando a tela e
    /// o estado atuais. Um callback antigo não interrompe uma animação mais nova.
    private func animateFrame(to targetFrame: NSRect, duration: TimeInterval) {
        let transitionID = frameTransition.begin()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = duration
            context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            panel.animator().setFrame(targetFrame, display: true)
        } completionHandler: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isPresented,
                      self.frameTransition.finish(transitionID) else { return }
                // A medição pode mudar enquanto o frame inicial está animando. Aplicar
                // o resultado no fim impede o animator de restaurar a altura antiga.
                guard let screen = self.currentScreen,
                      let frame = self.isExpanded
                        ? self.expandedFrame(on: screen)
                        : self.collapsedFrame(on: screen) else { return }
                self.panel.setFrame(frame, display: true)
                self.hoverView.frame = NSRect(origin: .zero, size: frame.size)
                self.layoutHostingView()
            }
        }
    }

    private func layoutHostingView() {
        hostingView?.frame = hoverView.bounds
        hostingView?.autoresizingMask = [.width, .height]
    }

    /// Frame do painel colapsado: começa no recorte do notch e se estende para a
    /// direita por `collapsedTrailingWidth`, sem ultrapassar a borda da tela.
    private func collapsedFrame(on screen: NSScreen) -> NSRect? {
        guard let notchFrame = NotchGeometry.notchFrame(on: screen) else { return nil }
        let maxWidth = screen.frame.maxX - notchFrame.minX
        let width = min(notchFrame.width + max(0, collapsedTrailingWidth), maxWidth)
        return NSRect(x: notchFrame.minX, y: notchFrame.minY, width: width, height: notchFrame.height)
    }

    /// Frame do painel expandido: `expandedSize` ancorado no topo-centro do notch.
    private func expandedFrame(on screen: NSScreen) -> NSRect? {
        guard let notchFrame = NotchGeometry.notchFrame(on: screen) else { return nil }
        return NSRect(
            x: notchFrame.midX - expandedSize.width / 2,
            y: notchFrame.maxY - expandedSize.height,
            width: expandedSize.width,
            height: expandedSize.height
        )
    }

    private func applyCollapsedFrame(animated: Bool) {
        guard !isExpanded, let screen = currentScreen,
              let frame = collapsedFrame(on: screen) else { return }

        refreshContent()

        if animated {
            animateFrame(to: frame, duration: 0.2)
        } else {
            frameTransition.invalidate()
            panel.setFrame(frame, display: true)
            hoverView.frame = NSRect(origin: .zero, size: frame.size)
            layoutHostingView()
        }
    }

    private func refreshContent() {
        guard let content else { return }

        let rootView = content(isExpanded, physicalNotchWidth, physicalNotchHeight)

        if let hostingView {
            hostingView.rootView = rootView
        } else {
            let hostingView = NotchHostingView(rootView: rootView)
            hostingView.frame = hoverView.bounds
            hostingView.autoresizingMask = [.width, .height]
            hoverView.addSubview(hostingView)
            self.hostingView = hostingView
        }
    }

    private func logDiagnosticState(
        mouse: NSPoint,
        screen: NSScreen,
        collapsed: NSRect,
        expanded: NSRect,
        shouldExpand: Bool
    ) {
        let physical = NotchGeometry.notchFrame(on: screen) ?? .zero
        let inPhysicalNotch = physical.contains(mouse)
        let inCollapsed = collapsed.contains(mouse)
        let inExpanded = expanded.contains(mouse)
        let inTimerBadge = inCollapsed && !inPhysicalNotch
        let hostingFrame = hostingView?.frame ?? .zero
        let state = [
            "expanded=\(isExpanded)",
            "shouldExpand=\(shouldExpand)",
            "physical=\(inPhysicalNotch)",
            "badge=\(inTimerBadge)",
            "expandedZone=\(inExpanded)",
            "key=\(panel.isKeyWindow)",
            "main=\(panel.isMainWindow)",
            "visible=\(panel.isVisible)",
            "activeSpace=\(panel.isOnActiveSpace)",
            "appActive=\(NSApp.isActive)",
            "occlusion=\(panel.occlusionState.rawValue)",
            "panel=\(NSStringFromRect(panel.frame))",
            "hover=\(NSStringFromRect(hoverView.frame))",
            "hosting=\(NSStringFromRect(hostingFrame))"
        ].joined(separator: " ")

        guard state != lastDiagnosticState else { return }
        lastDiagnosticState = state
        let topDistance = screen.frame.maxY - mouse.y
        logger.debug(
            "state \(state, privacy: .public) mouse=\(NSStringFromPoint(mouse), privacy: .public) topDistance=\(topDistance)"
        )
    }

    private func logMouseEvent(_ event: NSEvent, hitView: NSView?) {
        let hitViewName = hitView.map { String(describing: type(of: $0)) } ?? "nil"
        logger.notice(
            "mouseEvent type=\(String(describing: event.type), privacy: .public) location=\(NSStringFromPoint(event.locationInWindow), privacy: .public) hit=\(hitViewName, privacy: .public) expanded=\(self.isExpanded) key=\(self.panel.isKeyWindow)"
        )
    }

    func windowDidBecomeKey(_ notification: Notification) {
        logger.notice("windowDidBecomeKey expanded=\(self.isExpanded) frame=\(NSStringFromRect(self.panel.frame), privacy: .public)")
    }

    func windowDidResignKey(_ notification: Notification) {
        logger.notice("windowDidResignKey expanded=\(self.isExpanded) frame=\(NSStringFromRect(self.panel.frame), privacy: .public)")
    }
}
