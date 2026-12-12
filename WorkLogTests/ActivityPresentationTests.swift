import AppKit
import SwiftUI
import Testing
@testable import WorkLog

@MainActor
struct ActivityPresentationTests {
    @Test func suggestionFitsNotchAndFallbackWindowDoesNotTakeFocus() throws {
        let dependencies = DependencyContainer(modelContext: makeInMemoryContext())
        let timer = dependencies.timerService
        let monitor = dependencies.activityMonitor
        let original = Project(name: "BibleAI", client: "Cliente", dailyRate: 0, category: .work)
        let target = Project(name: "MoniqueDispatch", client: "Cliente", dailyRate: 0, category: .work)
        try dependencies.projectRepository.insert(original)
        try dependencies.projectRepository.insert(target)
        let now = Date.now
        try timer.start(project: original, since: now.addingTimeInterval(-5460))
        defer { try? timer.stop() }
        try monitor.setIdentifiers(ProjectIdentifiers(directories: ["/work/dispatch"]), for: target.id)
        var settings = ActivityPreferences()
        settings.mode = .assistant
        settings.readWindows = true
        try monitor.configure(settings)
        let code = ActivityContext(bundleID: "com.microsoft.VSCode", appName: "Code",
                                   documentPath: "/work/dispatch/Views.swift")
        for second in stride(from: -60, through: 0, by: 3) {
            monitor.process(code, at: now.addingTimeInterval(TimeInterval(second)))
        }
        let alert = try #require(monitor.suggestion)
        #expect(alert.kind == .switchProject)
        let content = NotchSuggestionView(alert: alert, monitor: monitor, timer: timer)
        let panel = ActivitySuggestionPanel(content: content)
        #expect(!panel.canBecomeKey)
        #expect(panel.styleMask.contains(.nonactivatingPanel))
        #expect(!panel.isVisible)
        let size = NSHostingView(rootView: content).fittingSize
        #expect(size.width == NotchPanelMetrics.contentWidth)
        #expect(size.height > 120 && size.height < 320)
        let root = NotchContentView(isExpanded: true, notchWidth: 180, notchHeight: 32,
                                    expandedContent: { content })
            .frame(width: NotchPanelMetrics.expandedWidth, height: size.height + 32)
            .padding(.horizontal, 26).padding(.bottom, 24)
            .background(Color(red: 0.23, green: 0.29, blue: 0.38))
        try render(root, name: "notch-atividades")
        #expect(timer.activeProject?.id == original.id)
        try render(ActivityDashboardView().environment(\.dependencies, dependencies)
            .frame(width: 680, height: 600), name: "painel-atividades")
        try monitor.accept(alert, retroactive: true)
        #expect(timer.activeProject?.id == target.id)
        #expect(timer.activeSession?.startTime == now.addingTimeInterval(-60))
        #expect(monitor.suggestion == nil)
        try render(ActivitySettingsView().environment(\.dependencies, dependencies).frame(width: 620, height: 540),
                   name: "configuracoes-atividades")
    }

    private func render(_ view: some View, name: String) throws {
        let host = NSHostingView(rootView: view.environment(\.locale, Locale(identifier: "pt_BR"))
            .environment(\.colorScheme, .light).background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: NSRect(origin: .zero, size: host.fittingSize),
                              styleMask: .borderless, backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        host.layoutSubtreeIfNeeded()
        let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: bitmap)
        let png = try #require(bitmap.representation(using: .png, properties: [:]))
        #expect(png.count > 3_000)
        if let output = ProcessInfo.processInfo.environment["WORKLOG_ACTIVITY_PREVIEW_DIR"] {
            let directory = URL(fileURLWithPath: output)
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try png.write(to: directory.appendingPathComponent(name + ".png"))
        }
    }
}
