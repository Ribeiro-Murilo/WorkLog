import Foundation
import Testing
@testable import WorkLog

@MainActor
struct ActivityDashboardTests {
    private let origin = Date(timeIntervalSince1970: 1_750_000_000)
    private func time(_ seconds: Int) -> Date { origin.addingTimeInterval(Double(seconds)) }
    private var range: DateInterval { DateInterval(start: origin, duration: 600) }

    private func record(
        _ start: Int, _ end: Int, _ rating: ActivityRating = .productive,
        project: UUID? = nil, domain: String? = nil
    ) -> ActivityRecord {
        ActivityRecord(
            start: time(start), end: time(end), bundleID: "browser", appName: "Navegador",
            domain: domain, category: .browsing, rating: rating, projectID: project
        )
    }

    @Test func productivityExcludesUnknownAndIgnoredAndClipsAtBothBoundaries() {
        let report = ActivityReport(records: [
            record(200, 300, .unproductive, domain: "video.example"),
            record(-40, 100, domain: "work.example"),
            record(100, 200, .neutral),
            record(300, 500, .ignored),
            record(500, 800, .unclassified)
        ], interval: range)
        #expect(report.monitored == 400)
        #expect(report.productive == 100)
        #expect(report.neutral == 100)
        #expect(report.unproductive == 100)
        #expect(report.productivity == 1.0 / 3)
        #expect(report.categories.map(\.duration) == [400])
        #expect(report.applications.count == 4)
        #expect(report.missing == 400)
        #expect(report.rows.first?.interval.start == origin)
        #expect(report.rows.last?.interval.end == range.end)
        #expect(ActivityReport(records: [record(0, 20, .unclassified)], interval: range).productivity == nil)
    }

    @Test func appTotalsKeepDifferentDomainsSeparateAndCombineRepeatedContexts() {
        let report = ActivityReport(records: [
            record(0, 15, domain: "one.example"),
            record(15, 35, domain: "two.example"),
            record(35, 70, domain: "one.example")
        ], interval: range)
        #expect(report.applications.map(\.duration) == [50, 20])
        #expect(report.applications.first?.domain == "one.example")
    }

    @Test func cutsTimelineAtEachPauseAndResumeAndAtTheCurrentInstant() {
        let a = Project(name: "A", client: "Cliente", dailyRate: 0, category: .work)
        let b = Project(name: "B", client: "Cliente", dailyRate: 0, category: .work)
        let running = Session(project: a, date: origin, startTime: origin, category: .work)
        running.workPeriods = [.init(start: origin, end: time(100)), .init(start: time(400), end: nil)]
        let closed = Session(project: b, date: origin, startTime: time(150), endTime: time(350),
                             durationSeconds: 200, category: .work, status: .completed)
        let report = ActivityReport(
            records: [record(-5, 600, project: b.id)], interval: range,
            logs: ActivityLogSpan.spans(for: [closed, running]), now: time(500)
        )
        #expect(report.rows.map(\.status) == [.divergent, .missing, .matching, .missing, .divergent])
        #expect(report.rows.map(\.interval.duration) == [100, 50, 200, 50, 100])
        #expect(Set(report.rows.map(\.id)).count == report.rows.count)
        #expect(report.rows.last?.source?.sessionID == running.id)
        #expect(report.missing == 100)
        #expect(report.divergent == 200)
        #expect(report.monitored == 500)
        #expect(report.reviewRows.count == 4)
    }

    @Test func unrecognizedContextIsNeverLabeledAsMatchingAndOverlapsCannotBeReassigned() {
        let a = Project(name: "A", client: "Cliente", dailyRate: 0, category: .work)
        let first = Session(project: a, date: origin, startTime: origin, endTime: time(30),
                            durationSeconds: 30, category: .work, status: .completed)
        let second = Session(project: a, date: origin, startTime: time(20), endTime: time(40),
                             durationSeconds: 20, category: .work, status: .completed)
        let report = ActivityReport(records: [record(0, 40)], interval: range,
                                    logs: ActivityLogSpan.spans(for: [first, second]))
        #expect(report.rows.map(\.status) == [.recorded, .conflict, .recorded])
        #expect(report.monitored == 40)
        #expect(report.reviewRows.isEmpty)
    }

    @Test func evenAdjacentCyclesRemainSeparatelyReviewable() {
        let project = Project(name: "A", client: "Cliente", dailyRate: 0, category: .work)
        let session = Session(project: project, date: origin, startTime: origin, endTime: time(75),
                              durationSeconds: 75, category: .work, status: .completed)
        session.workPeriods = [.init(start: origin, end: time(30)), .init(start: time(30), end: time(75))]
        let report = ActivityReport(records: [record(0, 75, project: UUID())], interval: range,
                                    logs: ActivityLogSpan.spans(for: [session]))
        #expect(report.reviewRows.map(\.interval.duration) == [30, 45])
        #expect(report.divergent == 75)
    }

    @Test func filtersApplyTogetherAndNeverDoubleCountOverlappingSamples() {
        let projectID = UUID()
        let input = [
            record(0, 60, project: projectID),
            record(50, 90, project: projectID),
            record(90, 130, .unproductive, project: projectID),
            record(130, 150)
        ]
        var filter = ActivityDashboardFilter(
            bundleID: "browser", projectID: projectID, category: .browsing, rating: .productive
        )
        #expect(ActivityReport(records: input, interval: range, filter: filter).monitored == 90)
        filter.bundleID = "editor"
        #expect(ActivityReport(records: input, interval: range, filter: filter).rows.isEmpty)
        filter.bundleID = nil
        filter.category = .ai
        #expect(ActivityReport(records: input, interval: range, filter: filter).rows.isEmpty)
    }

    @Test func staleReviewAndArchivedTargetsCannotChangeTime() throws {
        let context = makeInMemoryContext()
        let sessions = SessionRepository(modelContext: context)
        let projects = ProjectRepository(modelContext: context)
        let timer = TimerService(sessionRepository: sessions, projectRepository: projects,
                                 idleDetectionService: IdleDetectionService(idleThresholdMinutes: 10))
        let a = Project(name: "A", client: "Cliente", dailyRate: 0, category: .work)
        let b = Project(name: "B", client: "Cliente", dailyRate: 0, category: .work)
        try projects.insert(a)
        try projects.insert(b)
        let source = Session(project: a, date: origin, startTime: origin, endTime: time(120),
                             durationSeconds: 120, category: .work, status: .completed)
        try sessions.insert(source)
        let report = ActivityReport(records: [record(0, 200, project: b.id)], interval: range,
                                    logs: ActivityLogSpan.spans(for: [source]))
        let mismatch = try #require(report.reviewRows.first)
        let gap = try #require(report.reviewRows.last)
        source.updatedAt = time(45)
        #expect(throws: ActivityReconciliationError.sessionChanged) {
            try mismatch.confirm(targetID: b.id, projects: projects, sessions: sessions, timer: timer)
        }
        try projects.archive(b, archived: true)
        #expect(throws: ActivityReconciliationError.projectUnavailable) {
            try gap.confirm(targetID: b.id, projects: projects, sessions: sessions, timer: timer)
        }
        #expect(try sessions.fetchAll(for: nil).count == 1)
        try gap.confirm(targetID: a.id, projects: projects, sessions: sessions, timer: timer)
        #expect(try sessions.fetchAll(for: a).map(\.durationSeconds).sorted() == [80, 120])
        #expect(throws: (any Error).self) {
            try gap.confirm(targetID: a.id, projects: projects, sessions: sessions, timer: timer)
        }
        #expect(try sessions.fetchAll(for: a).count == 2)
    }

    @Test func reviewCanNarrowTheIntervalButNeverMoveTimeOutsideTheRow() throws {
        let context = makeInMemoryContext()
        let sessions = SessionRepository(modelContext: context)
        let projects = ProjectRepository(modelContext: context)
        let timer = TimerService(sessionRepository: sessions, projectRepository: projects,
                                 idleDetectionService: IdleDetectionService(idleThresholdMinutes: 10))
        let a = Project(name: "A", client: "Cliente", dailyRate: 0, category: .work)
        let b = Project(name: "B", client: "Cliente", dailyRate: 0, category: .work)
        try projects.insert(a)
        try projects.insert(b)
        let source = Session(project: a, date: origin, startTime: origin, endTime: time(120),
                             durationSeconds: 120, category: .work, status: .completed)
        try sessions.insert(source)
        let report = ActivityReport(records: [record(10, 70, project: b.id)], interval: range,
                                    logs: ActivityLogSpan.spans(for: [source]))
        let row = try #require(report.reviewRows.first)
        #expect(throws: ValidationError.invalidDateRange) {
            try row.confirm(targetID: b.id, selection: DateInterval(start: time(0), end: time(50)),
                            projects: projects, sessions: sessions, timer: timer)
        }
        try row.confirm(targetID: b.id, selection: DateInterval(start: time(15), end: time(65)),
                        projects: projects, sessions: sessions, timer: timer)
        #expect(try sessions.fetchAll(for: a).map(\.durationSeconds) == [70])
        let moved = try #require(sessions.fetchAll(for: b).first)
        #expect(moved.durationSeconds == 50)
        #expect(moved.startTime == time(15))
        #expect(moved.endTime == time(65))
        #expect(moved.note.isEmpty)
    }

    @Test func revisitingTheCurrentActivityDoesNotReloadTheWholeMonthOrDuplicateCheckpoints() {
        var cache = ActivityRecordCache()
        let old = record(0, 100)
        var current = record(100, 160)
        cache.update(in: range, historyRevision: 0, now: time(160)) { request in
            #expect(request == range)
            return [old, current]
        }
        let checkpoint = current
        current.end = time(190)
        let next = record(190, 200)
        cache.update(in: range, historyRevision: 0, now: time(200)) { request in
            #expect(request.start == current.start)
            return [checkpoint, current, next]
        }
        #expect(cache.records == [old, current, next])
        cache.update(in: range, historyRevision: 0, now: time(210)) { request in
            #expect(request.start == next.start)
            return [next]
        }
        #expect(ActivityReport(records: cache.records, interval: range).monitored == 200)
    }

    @Test func cacheHonorsClockChangesRetentionDeletionAndRollover() {
        var cache = ActivityRecordCache()
        let old = record(0, 100)
        let current = record(100, 180)
        cache.update(in: range, historyRevision: 0, now: time(180)) { _ in [old, current] }
        cache.update(in: range, historyRevision: 0, now: time(145)) { request in
            #expect(request == range)
            return [old, current]
        }
        #expect(ActivityReport(records: cache.records, interval: range, now: time(145)).monitored == 145)
        cache.update(in: range, historyRevision: 0, now: time(50)) { _ in [old, current] }
        cache.update(in: range, historyRevision: 0, now: time(65)) { request in
            #expect(request.start <= time(50))
            return [old, current]
        }
        cache.update(in: range, historyRevision: 1, now: time(240)) { request in
            #expect(request == range)
            return [current]
        }
        #expect(cache.records == [current])
        let tomorrow = DateInterval(start: time(600), duration: 600)
        let overnight = record(550, 660)
        cache.update(in: tomorrow, historyRevision: 1, now: time(660)) { request in
            #expect(request == tomorrow)
            return [overnight]
        }
        #expect(ActivityReport(records: cache.records, interval: tomorrow).monitored == 60)
        cache.update(in: tomorrow, historyRevision: 2, now: time(700)) { _ in [] }
        #expect(cache.records.isEmpty)
    }
}
