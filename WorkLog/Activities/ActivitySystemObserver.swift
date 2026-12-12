import AppKit
import CoreGraphics

/// Existe somente enquanto a coleta estiver autorizada e sem pausa manual.
@MainActor
final class ActivitySystemObserver {
    enum ConsoleState { case unavailable, locked, onConsole, unlocked }
    struct Inputs {
        var workspace: NotificationCenter
        var locks: NotificationCenter
        var session: () -> ConsoleState
        var application: () -> (pid_t, ActivityContext)?
        var idleSeconds: () -> TimeInterval
    }

    typealias Receiver = (ActivityContext?, Int, Bool, Bool, Date) -> Void
    private let preferences: ActivityPreferences
    private let inputs: Inputs
    private let receive: Receiver
    private let reader = WindowContextService()
    private var availability = ActivityAvailability()
    private var tokens: [(NotificationCenter, NSObjectProtocol)] = []
    private var poll: Task<Void, Never>?
    private var reading: Task<Void, Never>?

    init(preferences: ActivityPreferences, inputs: Inputs? = nil, receive: @escaping Receiver) {
        self.preferences = preferences
        self.receive = receive
        self.inputs = inputs ?? Inputs(
            workspace: NSWorkspace.shared.notificationCenter, locks: DistributedNotificationCenter.default(),
            session: { Self.consoleState }, application: { Self.application }, idleSeconds: { Self.secondsSinceInput }
        )
    }

    func start() {
        guard tokens.isEmpty, preferences.mode != .disabled else { return }
        let workspace = inputs.workspace
        observe(workspace, NSWorkspace.didActivateApplicationNotification) { $0.sample() }
        observe(workspace, NSWorkspace.activeSpaceDidChangeNotification) { $0.sample() }
        let changes: [(Notification.Name, Notification.Name, ActivityAvailability.Reason)] = [
            (NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification, .sleep),
            (NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification, .display),
            (NSWorkspace.sessionDidResignActiveNotification, NSWorkspace.sessionDidBecomeActiveNotification, .session)
        ]
        for (off, on, reason) in changes {
            observe(workspace, off) { $0.update(reason, suspended: true) }
            observe(workspace, on) { $0.update(reason, suspended: false) }
        }
        let distributed = inputs.locks
        observe(distributed, .init("com.apple.screenIsLocked")) { $0.update(.locked, suspended: true) }
        observe(distributed, .init("com.apple.screenIsUnlocked")) { $0.update(.locked, suspended: false) }
        sample()
        poll = Task { [weak self] in
            while !Task.isCancelled {
                // Também cobre trocas de janela/aba que não ativam um novo aplicativo.
                do { try await Task.sleep(for: .seconds(3), tolerance: .milliseconds(400)) }
                catch { return }
                if self?.availability.canCollect == true || self?.availability.waitingOnlyForUnlock == true {
                    self?.sample()
                }
            }
        }
    }

    private func observe(_ center: NotificationCenter, _ name: Notification.Name,
                         _ action: @escaping @MainActor @Sendable (ActivitySystemObserver) -> Void) {
        let token = center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self { action(self) } }
        }
        tokens.append((center, token))
    }

    private func update(_ reason: ActivityAvailability.Reason, suspended: Bool) {
        availability.update(reason, suspended: suspended)
        if suspended {
            reading?.cancel()
            receive(nil, 0, false, false, .now)
        } else { sample() }
    }

    private func sample() {
        reading?.cancel()
        let now = Date.now
        guard availability.canCollect || availability.waitingOnlyForUnlock else { return }
        let state = inputs.session()
        if availability.waitingOnlyForUnlock {
            // A notificação de desbloqueio pode se perder durante o repouso.
            guard state == .unlocked else { return }
            availability.update(.locked, suspended: false)
        }
        guard state != .locked, state != .unavailable, let (pid, app) = inputs.application(),
              !ActivityClassificationService.ignoresApplication(app, rules: preferences.rules) else {
            receive(nil, 0, false, false, now)
            return
        }
        let idle = inputs.idleSeconds() >= TimeInterval(preferences.idleMinutes * 60)
        let windows = preferences.readWindows
        if !windows && !idle {
            receive(app, Int(pid), false, false, now)
            return
        }
        reading = Task { [weak self, reader] in
            let result = await reader.read(app, pid: pid, includeWindow: windows, idle: idle)
            guard let self, !Task.isCancelled, self.availability.canCollect,
                  self.inputs.application()?.0 == pid else { return }
            self.receive(result.context, result.windowID, idle, result.playing, now)
        }
    }

    private static var application: (pid_t, ActivityContext)? {
        guard let front = NSWorkspace.shared.frontmostApplication, !front.isTerminated,
              let name = front.localizedName, front.bundleIdentifier != "com.apple.loginwindow",
              front.bundleIdentifier != "com.apple.ScreenSaver.Engine" else { return nil }
        return (front.processIdentifier, ActivityContext(bundleID: front.bundleIdentifier ?? name, appName: name))
    }

    private static var secondsSinceInput: TimeInterval {
        guard let anyEvent = CGEventType(rawValue: ~0) else { return 0 }
        return CGEventSource.secondsSinceLastEventType(.hidSystemState, eventType: anyEvent)
    }

    private static var consoleState: ConsoleState {
        guard let session = CGSessionCopyCurrentDictionary() as? [String: Any],
              session[kCGSessionOnConsoleKey as String] as? Bool != false,
              session[kCGSessionLoginDoneKey as String] as? Bool != false else { return .unavailable }
        guard let locked = session["CGSSessionScreenIsLocked"] as? Bool else { return .onConsole }
        return locked ? .locked : .unlocked
    }

    isolated deinit {
        poll?.cancel()
        reading?.cancel()
        for (center, token) in tokens { center.removeObserver(token) }
    }
}
