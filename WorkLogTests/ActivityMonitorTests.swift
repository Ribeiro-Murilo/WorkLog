import AppKit
import Foundation
import Testing
@testable import WorkLog

@MainActor
struct ActivityMonitorTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let editor = ActivitySample(bundleID: "com.microsoft.VSCode", appName: "Code", windowID: 1)
    private func time(_ second: TimeInterval) -> Date { start.addingTimeInterval(second) }

    @Test func oneForegroundIntervalPerWindowEvenWithIdenticalAppAndRating() throws {
        var recorder = ActivityRecorder()
        var next = editor
        next.windowID = 2
        #expect(recorder.observe(editor, at: start) == nil)
        #expect(recorder.observe(editor, at: time(5)) == nil)
        let firstResult = recorder.observe(next, at: time(8))
        let first = try #require(firstResult)
        let secondResult = recorder.observe(nil, at: time(10))
        let second = try #require(secondResult)
        #expect(first.start == start)
        #expect(first.end == time(8))
        #expect(second.start == first.end)
        #expect(second.end == time(10))
        #expect(first.id != second.id)
        #expect(recorder.current == nil)
    }

    @Test func inactivityAndLongGapsNeverExtendThePreviousInterval() throws {
        var recorder = ActivityRecorder()
        _ = recorder.observe(editor, at: start)
        _ = recorder.observe(editor, at: time(3))
        let firstResult = recorder.observe(editor, at: time(300))
        let first = try #require(firstResult)
        #expect(first.end == time(3))
        #expect(recorder.current?.start == time(300))
        let secondResult = recorder.observe(nil, at: time(305))
        let second = try #require(secondResult)
        #expect(recorder.observe(nil, at: time(310)) == nil)
        #expect(second.end == time(305))
        #expect(recorder.observe(editor, at: time(311)) == nil)
        #expect(recorder.current?.start == time(311))
    }

    @Test func idleMediaRequiresPlaybackInTheFocusedApplication() {
        let video = ActivityContext(bundleID: "com.apple.Safari", appName: "Safari", domain: "www.netflix.com")
        var preferences = ActivityPreferences()
        preferences.mode = .observer
        preferences.readWindows = true
        preferences.allowedDomains = ["netflix.com"]
        let policy = ActivityCapturePolicy(preferences: preferences, identifiers: [:])
        #expect(policy.sample(video, windowID: 1, idle: true, playing: false) == nil)
        #expect(policy.sample(video, windowID: 1, idle: true, playing: true)?.category == .entertainment)
        let editor = ActivityContext(bundleID: "com.microsoft.VSCode", appName: "Code")
        #expect(policy.sample(editor, windowID: 1, idle: true, playing: true) == nil)
    }

    @Test func disabledAndPrivateContextsAreDroppedAndUnknownHostsAreRedacted() throws {
        let safari = ActivityContext(bundleID: "com.apple.Safari", appName: "Safari",
                                     windowTitle: "Privado", domain: "notes.work.example")
        var preferences = ActivityPreferences()
        func sample(_ context: ActivityContext) -> ActivitySample? {
            ActivityCapturePolicy(preferences: preferences, identifiers: [:])
                .sample(context, windowID: 0, idle: false, playing: false)
        }
        #expect(sample(safari) == nil)
        preferences.mode = .assistant
        preferences.readWindows = true
        let generic = try #require(sample(safari))
        #expect(generic.domain == nil)
        preferences.allowedDomains = ["work.example"]
        #expect(sample(safari)?.domain == "work.example")
        preferences.privateDomains = ["notes.work.example"]
        #expect(sample(safari) == nil)
        var unknownBrowser = safari
        unknownBrowser.domain = nil
        #expect(sample(unknownBrowser) == nil)
        let native = ActivityContext(bundleID: "com.microsoft.VSCode", appName: "Code")
        #expect(sample(native) != nil)
        preferences.rules = [ActivityRule(bundleID: native.bundleID, rating: .ignored)]
        #expect(sample(native) == nil)
    }

    @Test func titlePathAndUnapprovedDomainsNeverEnterTheRecord() throws {
        let project = UUID()
        var preferences = ActivityPreferences()
        preferences.mode = .assistant
        preferences.readWindows = true
        let links = [project: ProjectIdentifiers(directories: ["/work/private-project"])]
        let context = ActivityContext(bundleID: "com.microsoft.VSCode", appName: "Code",
                                      windowTitle: "secret-window", documentPath: "/work/private-project/file.swift")
        let policy = ActivityCapturePolicy(preferences: preferences, identifiers: links)
        let sample = try #require(policy.sample(context, windowID: 44, idle: false, playing: false))
        var recorder = ActivityRecorder()
        _ = recorder.observe(sample, at: start)
        let recordResult = recorder.observe(nil, at: time(4))
        let record = try #require(recordResult)
        #expect(record.projectID == project)
        let stored = String(decoding: try JSONEncoder().encode(record), as: UTF8.self)
        #expect(!stored.contains("secret-window"))
        #expect(!stored.contains("private-project"))
        #expect(!stored.contains("file.swift"))
        #expect(!stored.contains("windowID"))
    }

    @Test func lockAndSleepSignalsMustClearIndependently() {
        var state = ActivityAvailability()
        state.update(.locked, suspended: true)
        state.update(.display, suspended: true)
        state.update(.display, suspended: false)
        #expect(!state.canCollect)
        state.update(.locked, suspended: false)
        #expect(state.canCollect)
        state.update(.session, suspended: true)
        state.update(.sleep, suspended: true)
        state.update(.sleep, suspended: false)
        #expect(!state.canCollect)
    }

    @Test func restrictedRulesDoNotAuthorizeTheSameDomainInOtherApplicationsOrTitles() {
        var preferences = ActivityPreferences()
        preferences.mode = .observer
        preferences.readWindows = true
        preferences.rules = [
            ActivityRule(appName: "Safari", domain: "bank.example", rating: .ignored),
            ActivityRule(domain: "bank.example", titleContains: "Curso", category: .media, rating: .productive)
        ]
        let policy = ActivityCapturePolicy(preferences: preferences, identifiers: [:])
        var browser = ActivityContext(bundleID: "com.google.Chrome", appName: "Chrome",
                                      windowTitle: "Conta", domain: "bank.example")
        let other = policy.sample(browser, windowID: 1, idle: false, playing: false)
        #expect(other != nil)
        #expect(other?.domain == nil)
        browser.windowTitle = "Curso"
        #expect(policy.sample(browser, windowID: 1, idle: false, playing: false)?.domain == "bank.example")
        browser.bundleID = "com.apple.Safari"
        browser.appName = "Safari"
        #expect(policy.sample(browser, windowID: 1, idle: false, playing: false) == nil)
    }

    @Test func systemEventsRespectOptInAndDoNotResumeAcrossOutstandingLocksOrSleep() {
        let apps = NotificationCenter()
        let locks = NotificationCenter()
        let inputs = ActivitySystemObserver.Inputs(
            workspace: apps, locks: locks, session: { .onConsole },
            application: { (123, ActivityContext(bundleID: "com.example.Code", appName: "Editor")) },
            idleSeconds: { 0 }
        )
        var names: [String?] = []
        var preferences = ActivityPreferences()
        let disabled = ActivitySystemObserver(preferences: preferences, inputs: inputs) { app, _, _, _, _ in
            names.append(app?.appName)
        }
        disabled.start()
        apps.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        #expect(names.isEmpty)
        preferences.mode = .observer
        var source: ActivitySystemObserver? = ActivitySystemObserver(preferences: preferences, inputs: inputs) {
            app, _, _, _, _ in names.append(app?.appName)
        }
        source?.start()
        #expect(names == ["Editor"])
        locks.post(name: .init("com.apple.screenIsLocked"), object: nil)
        apps.post(name: NSWorkspace.screensDidSleepNotification, object: nil)
        locks.post(name: .init("com.apple.screenIsUnlocked"), object: nil)
        apps.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        #expect(names.compactMap { $0 } == ["Editor"])
        apps.post(name: NSWorkspace.screensDidWakeNotification, object: nil)
        #expect(names.compactMap { $0 } == ["Editor", "Editor"])
        let count = names.count
        source = nil
        apps.post(name: NSWorkspace.didActivateApplicationNotification, object: nil)
        #expect(names.count == count)
    }

    @Test func missedUnlockRequiresPositiveEvidenceBeforeCollectingAgain() {
        let apps = NotificationCenter()
        let locks = NotificationCenter()
        var state = ActivitySystemObserver.ConsoleState.onConsole
        let inputs = ActivitySystemObserver.Inputs(
            workspace: apps, locks: locks, session: { state },
            application: { (123, ActivityContext(bundleID: "app", appName: "App")) }, idleSeconds: { 0 }
        )
        var count = 0
        var preferences = ActivityPreferences()
        preferences.mode = .observer
        let observer = ActivitySystemObserver(preferences: preferences, inputs: inputs) { app, _, _, _, _ in
            if app != nil { count += 1 }
        }
        observer.start()
        locks.post(name: .init("com.apple.screenIsLocked"), object: nil)
        apps.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        #expect(count == 1)
        state = .unlocked
        apps.post(name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)
        #expect(count == 2)
    }
}
