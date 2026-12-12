import Foundation
import Testing
@testable import WorkLog

@MainActor
struct ActivitySuggestionTests {
    private let start = Date(timeIntervalSinceReferenceDate: 800_000_000)
    private let target = UUID()
    private let running = ActivityTimerState(sessionID: UUID(), projectID: UUID(), revision: 1)
    private var config: ActivityPreferences {
        var preferences = ActivityPreferences()
        preferences.mode = .assistant
        return preferences
    }
    private var work: ActivitySample {
        ActivitySample(bundleID: "com.microsoft.VSCode", appName: "Code", windowID: 1, category: .development,
                       rating: .productive, projectID: target, confidence: .high)
    }
    private func time(_ seconds: TimeInterval) -> Date { start.addingTimeInterval(seconds) }

    @Test func requiresStableProjectAndUsesFirstObservationAsBoundary() throws {
        var service = ActivitySuggestionService()
        func update(_ sample: ActivitySample?, _ seconds: TimeInterval) -> ActivitySuggestion? {
            service.update(sample, timer: running, preferences: config, at: time(seconds))
        }
        #expect(update(work, 0) == nil)
        #expect(update(work, 59) == nil)
        #expect(update(nil, 60) == nil)
        #expect(update(work, 61) == nil)
        var otherWindow = work
        otherWindow.windowID = 5
        #expect(update(otherWindow, 120) == nil)
        let suggestion = try #require(update(otherWindow, 121))
        #expect(suggestion.kind == .switchProject)
        #expect(suggestion.projectID == target)
        #expect(suggestion.since == time(61))
        #expect(suggestion.prefersRetroactive)
        #expect(suggestion.expires == time(136))
        #expect(update(work, 136) == nil)
        #expect(update(work, 137) == nil)
    }

    @Test func timerRevisionCancelsEvenIfTheSameSessionWasResumed() {
        var service = ActivitySuggestionService()
        _ = service.update(work, timer: running, preferences: config, at: start)
        #expect(service.update(work, timer: running, preferences: config, at: time(60)) != nil)
        var resumed = running
        resumed.revision += 1
        #expect(service.update(work, timer: resumed, preferences: config, at: time(61)) == nil)
        #expect(service.update(work, timer: resumed, preferences: config, at: time(120)) == nil)
        #expect(service.update(work, timer: resumed, preferences: config, at: time(121))?.since == time(61))
    }

    @Test func ignoresWeakSignalsAndStaysSilentInObserverMode() {
        var service = ActivitySuggestionService()
        var weakSignal = work
        weakSignal.confidence = .low
        var observer = config
        observer.mode = .observer
        for instant in [0.0, 60, 240, 900] {
            #expect(service.update(weakSignal, timer: running, preferences: config, at: time(instant)) == nil)
        }
        for instant in [901.0, 1200] {
            #expect(service.update(work, timer: running, preferences: observer, at: time(instant)) == nil)
        }
    }

    @Test func dismissalSurvivesFocusChangesWithoutModifyingTheTimer() throws {
        var service = ActivitySuggestionService()
        _ = service.update(work, timer: running, preferences: config, at: start)
        let alertResult = service.update(work, timer: running, preferences: config, at: time(60))
        let alert = try #require(alertResult)
        service.dismiss(alert, at: time(62), for: 900)
        _ = service.update(nil, timer: running, preferences: config, at: time(65))
        _ = service.update(work, timer: running, preferences: config, at: time(70))
        #expect(service.update(work, timer: running, preferences: config, at: time(961)) == nil)
        let nextResult = service.update(work, timer: running, preferences: config, at: time(962))
        let next = try #require(nextResult)
        #expect(next.id != alert.id)
        #expect(next.since == time(70))
    }

    @Test func startResumeAndUnproductivePauseUseIndependentThresholds() {
        var service = ActivitySuggestionService()
        let stopped = ActivityTimerState()
        _ = service.update(work, timer: stopped, preferences: config, at: start)
        #expect(service.update(work, timer: stopped, preferences: config, at: time(179)) == nil)
        #expect(service.update(work, timer: stopped, preferences: config, at: time(180))?.kind == .start)
        let paused = ActivityTimerState(resumableProjectID: target, revision: 2)
        _ = service.update(work, timer: paused, preferences: config, at: time(181))
        #expect(service.update(work, timer: paused, preferences: config, at: time(361))?.kind == .resume)
        let video = ActivitySample(bundleID: "com.apple.Safari", appName: "Safari", windowID: 2, domain: "netflix.com",
                                   category: .entertainment, rating: .unproductive)
        _ = service.update(video, timer: running, preferences: config, at: time(362))
        #expect(service.update(video, timer: running, preferences: config, at: time(661)) == nil)
        #expect(service.update(video, timer: running, preferences: config, at: time(662))?.kind == .pause)
        #expect(service.update(video, timer: stopped, preferences: config, at: time(663)) == nil)
    }

    @Test func mediumConfidenceSuggestsNowAndNeverBackdatesByDefault() {
        var service = ActivitySuggestionService()
        var sample = work
        sample.confidence = .medium
        _ = service.update(sample, timer: running, preferences: config, at: start)
        #expect(service.update(sample, timer: running, preferences: config, at: time(60))?.prefersRetroactive == false)
    }

    @Test func attentionExpandsCollapsedNotchWithoutHoverOrPin() {
        #expect(NotchHoverPolicy.shouldExpand(isExpanded: false, isPinned: false, isEditing: false,
                                              containsExpanded: false, containsCollapsed: false, hasSuggestion: true))
        #expect(!NotchHoverPolicy.shouldExpand(isExpanded: true, isPinned: false, isEditing: false,
                                               containsExpanded: false, containsCollapsed: false, hasSuggestion: false))
    }
}
