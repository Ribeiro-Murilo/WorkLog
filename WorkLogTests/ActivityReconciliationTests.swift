import Foundation
import SwiftData
import Testing
@testable import WorkLog

@MainActor
struct ActivityReconciliationTests {
    private let base = Date(timeIntervalSinceReferenceDate: 700_000_000)

    private func time(_ seconds: TimeInterval) -> Date {
        base.addingTimeInterval(seconds)
    }

    @MainActor
    private struct Fixture {
        let context = makeInMemoryContext()
        let projects: ProjectRepository
        let sessions: SessionRepository
        let timer: TimerService
        let original = Project(name: "BibleAI", client: "A", dailyRate: 400, category: .work)
        let target = Project(name: "WorkLog", client: "B", dailyRate: 0, category: .personal)

        init() throws {
            projects = ProjectRepository(modelContext: context)
            sessions = SessionRepository(modelContext: context)
            timer = TimerService(sessionRepository: sessions, projectRepository: projects,
                                 idleDetectionService: IdleDetectionService(idleThresholdMinutes: 10))
            try projects.insert(original)
            try projects.insert(target)
        }
    }

    @Test func switchRedistributesFortyMinutesInOneRevisionAndLeavesEarlierCyclesIntact() throws {
        let f = try Fixture()
        let timer: TimerServiceProtocol = f.timer
        try timer.start(project: f.original, since: base)
        let source = try #require(timer.activeSession)
        source.note = "Anotação original"
        let prior = SessionWorkPeriod(start: base, end: time(1_800))
        source.workPeriods = [prior, .init(start: time(3_600), end: nil)]
        source.durationSeconds = 1_800
        try f.sessions.update(source)
        let revision = f.sessions.dataRevision
        let before = source.elapsedDuration(at: time(9_600))

        try timer.switchProject(to: f.target, since: time(7_200), expectedSessionID: source.id)

        let destination = try #require(timer.activeSession)
        #expect(f.sessions.dataRevision == revision + 1)
        #expect(source.status == .paused)
        #expect(source.note == "Anotação original")
        #expect(source.workPeriods == [prior, .init(start: time(3_600), end: time(7_200))])
        #expect(source.endTime == time(7_200))
        #expect(source.durationSeconds == 5_400)
        #expect(destination.project?.id == f.target.id)
        #expect(destination.category == .personal)
        #expect(destination.workPeriods == [.init(start: time(7_200), end: nil)])
        #expect(destination.elapsedDuration(at: time(9_600)) == 2_400)
        #expect(source.durationSeconds + destination.elapsedDuration(at: time(9_600)) == before)
        #expect(try f.sessions.fetchAll(for: nil).filter { $0.status == .running }.count == 1)
        try timer.stop()
    }

    @Test func switchNowUsesOneExactBoundaryAndRejectsObsoleteSuggestions() throws {
        let f = try Fixture()
        try f.timer.start(project: f.original, since: base)
        let source = try #require(f.timer.activeSession)
        let boundary = Date.now
        try f.timer.switchProject(to: f.target, since: boundary, expectedSessionID: source.id)
        let current = try #require(f.timer.activeSession)
        #expect(source.endTime == boundary)
        #expect(current.startTime == boundary)
        #expect(throws: ActivityReconciliationError.sessionChanged) {
            try f.timer.switchProject(to: f.original, since: .now, expectedSessionID: source.id)
        }
        #expect(f.timer.activeSession?.id == current.id)
        try f.timer.stop()
    }

    @Test func manualSwitchAlsoUsesOneBoundaryAndOneSave() throws {
        let f = try Fixture()
        try f.timer.start(project: f.original)
        let source = try #require(f.timer.activeSession)
        let before = f.sessions.dataRevision
        try f.timer.start(project: f.target)
        #expect(f.sessions.dataRevision == before + 1)
        #expect(source.endTime == f.timer.activeSession?.startTime)
        #expect(source.status == .paused)
        #expect(f.timer.activeProject?.id == f.target.id)
        try f.timer.stop()
    }

    @Test func manualStartChecksFutureReservationsAndArchivedProjectsBeforeChangingTheTimer() throws {
        let f = try Fixture()
        try f.timer.start(project: f.original)
        let source = try #require(f.timer.activeSession)
        try f.projects.archive(f.target, archived: true)
        #expect(throws: ActivityReconciliationError.projectUnavailable) { try f.timer.start(project: f.target) }
        #expect(f.timer.activeSession?.id == source.id)
        try f.projects.archive(f.target, archived: false)
        try f.timer.stop()
        let future = Date.now.addingTimeInterval(120)
        try f.timer.addManualSession(project: f.original, startTime: future, endTime: future.addingTimeInterval(60), note: "")
        #expect(throws: ValidationError.overlappingSession) { try f.timer.start(project: f.target) }
        #expect(f.timer.activeSession == nil)
        #expect(try f.sessions.fetchActiveSession() == nil)
    }

    @Test func cannotTransferTimeFromBeforeResumeOrAcrossAPause() throws {
        let f = try Fixture()
        try f.timer.start(project: f.original, since: base)
        let source = try #require(f.timer.activeSession)
        let cycles: [SessionWorkPeriod] = [.init(start: base, end: time(100)), .init(start: time(300), end: nil)]
        source.durationSeconds = 100
        source.workPeriods = cycles
        try f.sessions.update(source)
        let revision = f.sessions.dataRevision
        #expect(throws: ActivityReconciliationError.self) {
            try f.timer.switchProject(to: f.target, since: time(60), expectedSessionID: source.id)
        }
        #expect(throws: ActivityReconciliationError.self) {
            try f.timer.reassign(interval: DateInterval(start: time(60), end: time(360)), from: source.id, to: f.target)
        }
        #expect(f.sessions.dataRevision == revision)
        #expect(source.workPeriods == cycles)
        try f.timer.switchProject(to: f.target, since: time(300), expectedSessionID: source.id)
        #expect(source.workPeriods == [cycles[0]])
        #expect(source.endTime == time(100))
        #expect(source.durationSeconds == 100)
        try f.timer.stop()
    }

    @Test func startRevalidatesProjectsTimesAndRunningStateWithoutPausingAnotherTimer() throws {
        let f = try Fixture()
        #expect(throws: ValidationError.self) {
            try f.timer.start(project: f.original, since: Date.now.addingTimeInterval(60))
        }
        try f.projects.archive(f.target, archived: true)
        #expect(throws: ActivityReconciliationError.projectUnavailable) {
            try f.timer.start(project: f.target, since: base)
        }
        try f.timer.start(project: f.original, since: base)
        let current = try #require(f.timer.activeSession)
        #expect(throws: ActivityReconciliationError.projectUnavailable) {
            try f.timer.switchProject(to: f.target, since: time(60), expectedSessionID: current.id)
        }
        try f.projects.archive(f.target, archived: false)
        #expect(throws: ActivityReconciliationError.sessionChanged) {
            try f.timer.start(project: f.target, since: time(60))
        }
        #expect(try f.sessions.fetchAll(for: nil).count == 1)
        #expect(f.timer.activeProject?.id == f.original.id)
        #expect(f.timer.elapsed >= Date.now.timeIntervalSince(base) - 2)
        try f.timer.stop()
    }

    @Test func openTimerRejectsOverlapsIncludingFutureBookingsButAcceptsAdjacentTimes() throws {
        let f = try Fixture()
        try f.timer.addManualSession(project: f.target, startTime: base, endTime: time(100), note: "")
        #expect(throws: ValidationError.overlappingSession) {
            try f.timer.start(project: f.original, since: time(20))
        }
        try f.timer.start(project: f.original, since: time(100))
        let source = try #require(f.timer.activeSession)
        let future = Date.now.addingTimeInterval(3_600)
        let booking = Session(project: f.target, date: future, startTime: future, endTime: future.addingTimeInterval(60),
                              durationSeconds: 60, category: .personal, status: .completed)
        try f.sessions.insert(booking)
        #expect(throws: ValidationError.overlappingSession) {
            try f.timer.switchProject(to: f.target, since: time(120), expectedSessionID: source.id)
        }
        #expect(source.status == .running)
        #expect(source.endTime == nil)
        try f.timer.stop()
    }

    @Test func reviewingPartOfRunningCycleSplitsOnlyTheChosenRange() throws {
        let f = try Fixture()
        try f.timer.start(project: f.original, since: base)
        let source = try #require(f.timer.activeSession)
        try f.timer.reassign(interval: DateInterval(start: time(100), end: time(400)), from: source.id, to: f.target)
        let moved = try #require(f.sessions.fetchAll(for: f.target).first)
        #expect(f.timer.activeSession?.id == source.id)
        #expect(f.timer.activeProject?.id == f.original.id)
        #expect(source.status == .running)
        #expect(source.durationSeconds == 100)
        #expect(source.workPeriods == [.init(start: base, end: time(100)), .init(start: time(400), end: nil)])
        #expect(moved.status == .completed)
        #expect(moved.durationSeconds == 300)
        #expect(source.elapsedDuration(at: time(600)) + moved.durationSeconds == 600)
        #expect(throws: ActivityReconciliationError.self) {
            try f.timer.reassign(interval: DateInterval(start: time(100), end: time(400)), from: source.id, to: f.target)
        }
        try f.timer.stop()
    }

    @Test func reviewingClosedSessionPreservesNotesTotalsAndIssuedInvoice() throws {
        let f = try Fixture()
        try f.timer.addManualSession(project: f.original, startTime: base, endTime: time(600), note: "Revisão")
        let source = try #require(f.sessions.fetchAll(for: f.original).first)
        let line = InvoiceLineItem(date: base, projectName: f.original.name, durationSeconds: 600, value: 10)
        let invoice = Invoice(number: 1, client: f.original.client, periodStart: base, periodEnd: time(600), lineItems: [line])
        f.context.insert(invoice)
        try f.context.save()
        let revision = f.sessions.dataRevision
        try f.timer.reassign(interval: DateInterval(start: time(100), end: time(400)), from: source.id, to: f.target)
        #expect(f.sessions.dataRevision == revision + 1)
        #expect(source.note == "Revisão")
        #expect(source.workPeriods == [.init(start: base, end: time(100)), .init(start: time(400), end: time(600))])
        #expect(source.durationSeconds == 300)
        #expect(try f.sessions.fetchAll(for: nil).reduce(0) { $0 + $1.recordedDuration() } == 600)
        #expect(invoice.lineItems == [line])
        #expect(invoice.totalValue == 10)
        #expect(!f.timer.isRunning)
    }

    @Test func movingEntirePeriodKeepsIdentityAndAvoidsAnEmptySession() throws {
        let f = try Fixture()
        try f.timer.addManualSession(project: f.original, startTime: base, endTime: time(600), note: "Revisão")
        let source = try #require(f.sessions.fetchAll(for: f.original).first)
        try f.timer.reassign(interval: DateInterval(start: base, end: time(600)), from: source.id, to: f.target)
        #expect(try f.sessions.fetchAll(for: f.original).isEmpty)
        #expect(try f.sessions.fetchAll(for: f.target).map(\.id) == [source.id])
        #expect(source.category == .personal)
        #expect(source.note == "Revisão")
        #expect(source.durationSeconds == 600)
    }

    @Test func switchingAtTheFirstInstantPersistsExactlyOneOpenSession() throws {
        let f = try Fixture()
        try f.timer.start(project: f.original, since: base)
        let source = try #require(f.timer.activeSession)
        try f.timer.switchProject(to: f.target, since: base, expectedSessionID: source.id)
        let reader = ModelContext(f.context.container)
        let records = try reader.fetch(FetchDescriptor<Session>())
        #expect(records.count == 1)
        #expect(records.first?.project?.id == f.target.id)
        #expect(records.first?.status == .running)
        #expect(records.first?.workPeriods == [SessionWorkPeriod(start: base, end: nil)])
        #expect(f.timer.activeProject?.id == f.target.id)
        try f.timer.stop()
    }

    @Test func partialDayCorrectionsPreserveFractionsAndMoveTheSourceBoundaries() throws {
        let f = try Fixture()
        let midnight = Calendar.current.startOfDay(for: base)
        let start = midnight.addingTimeInterval(-10.75)
        let end = midnight.addingTimeInterval(40.5)
        try f.timer.addManualSession(project: f.original, startTime: start, endTime: end, note: "")
        let source = try #require(f.sessions.fetchAll(for: f.original).first)
        let prefix = DateInterval(start: start, end: midnight.addingTimeInterval(10.5))
        let suffix = DateInterval(start: midnight.addingTimeInterval(30.25), end: end)
        try f.timer.reassign(interval: prefix, from: source.id, to: f.target)
        try f.timer.reassign(interval: suffix, from: source.id, to: f.target)
        #expect(source.startTime == prefix.end)
        #expect(source.endTime == suffix.start)
        #expect(source.date == midnight)
        #expect(source.durationSeconds == 19.75)
        let all = try f.sessions.fetchAll(for: nil)
        #expect(all.reduce(0) { $0 + $1.recordedDuration() } == 51.25)
        #expect(all.flatMap(\.occupiedWorkIntervals).sorted { $0.start < $1.start } ==
                [prefix, DateInterval(start: prefix.end, end: suffix.start), suffix])
    }

    @Test func resumeCannotAddAnOpenCycleBeforeAnExistingFutureCycle() throws {
        let f = try Fixture()
        let future = Date.now.addingTimeInterval(3_600)
        let paused = Session(project: f.original, date: future, startTime: future,
                             endTime: future.addingTimeInterval(60), durationSeconds: 60, category: .work, status: .paused)
        try f.sessions.insert(paused)
        #expect(throws: ValidationError.overlappingSession) { try f.timer.resume() }
        #expect(paused.status == .paused)
        #expect(paused.workPeriods.count == 1)
        #expect(!f.timer.isRunning)
    }

    @Test func rejectsAdjustedLegacyDurationAndMalformedCyclesInsteadOfReplacingHistory() throws {
        let f = try Fixture()
        let adjusted = Session(project: f.original, date: base, startTime: base, endTime: time(300),
                               durationSeconds: 50, category: .work, status: .completed)
        try f.sessions.insert(adjusted)
        let interval = DateInterval(start: time(270), end: time(300))
        #expect(throws: ActivityReconciliationError.invalidPeriods) {
            try f.timer.reassign(interval: interval, from: adjusted.id, to: f.target)
        }
        adjusted.workPeriodsData = Data([0xff])
        adjusted.durationSeconds = 300
        try f.sessions.update(adjusted)
        #expect(throws: ActivityReconciliationError.invalidPeriods) {
            try f.timer.reassign(interval: interval, from: adjusted.id, to: f.target)
        }
        #expect(adjusted.workPeriodsData == Data([0xff]))
        #expect(try f.sessions.fetchAll(for: f.target).isEmpty)
    }

    @Test func resumedSessionCannotPublishADuplicateOfAPreviouslySynchronizedCycle() throws {
        let f = try Fixture()
        let source = Session(project: f.original, date: base, startTime: base, endTime: time(600),
                             durationSeconds: 600, category: .work, status: .paused)
        try f.sessions.insert(source)
        let sync = SwiftDataSyncRecordStore(modelContext: f.context)
        let before = try sync.snapshot().filter { $0.key.entity == .session }
        #expect(before.count == 1)
        try f.timer.resume()
        let interval = DateInterval(start: time(50), end: time(150))
        #expect(throws: ActivityReconciliationError.self) {
            try f.timer.reassign(interval: interval, from: source.id, to: f.target)
        }
        // Enquanto a origem está em andamento o outro Mac preserva sua última pausa integral.
        #expect(try sync.snapshot().filter { $0.key.entity == .session }.isEmpty)
        #expect(f.timer.activeSession?.id == source.id)
        try f.timer.pause()
        try f.timer.reassign(interval: interval, from: source.id, to: f.target)
        #expect(try sync.snapshot().filter { $0.key.entity == .session }.count == 2)
        #expect(source.workedDuration(in: DateInterval(start: base, end: time(600))) == 500)
    }

    @Test func failedTransactionRollsBackOnlyItsOwnChangesAndPublishesNoRevision() throws {
        struct Failure: Error {}
        let f = try Fixture()
        try f.timer.start(project: f.original, since: base)
        let source = try #require(f.timer.activeSession)
        let revision = f.sessions.dataRevision
        #expect(throws: Failure.self) {
            try f.sessions.saveReconciliation {
                source.status = .paused
                f.context.insert(Session(project: f.target, date: base, startTime: base, category: .personal))
                throw Failure()
            }
        }
        #expect(source.status == .running)
        #expect(try f.sessions.fetchAll(for: nil).count == 1)
        #expect(f.sessions.dataRevision == revision)
        f.original.name = "Edição pendente"
        #expect(throws: ActivityReconciliationError.pendingChanges) {
            try f.timer.switchProject(to: f.target, since: time(120), expectedSessionID: source.id)
        }
        #expect(f.original.name == "Edição pendente")
        #expect(f.context.hasChanges)
        #expect(f.timer.activeSession?.id == source.id)
        try f.projects.update(f.original)
        try f.timer.stop()
    }

    @Test func pauseAndResumeCannotSaveEditsFromAnotherScreen() throws {
        let f = try Fixture()
        try f.timer.start(project: f.original, since: base)
        let source = try #require(f.timer.activeSession)
        f.target.name = "Ainda editando"
        #expect(throws: ActivityReconciliationError.pendingChanges) { try f.timer.pause() }
        #expect(f.timer.activeSession?.id == source.id)
        #expect(source.status == .running)
        #expect(source.endTime == nil)
        #expect(f.context.hasChanges)
        #expect(f.target.name == "Ainda editando")
        try f.projects.update(f.target)
        try f.timer.pause()
        let closed = source.workPeriods
        f.target.name = "Nova edição"
        #expect(throws: ActivityReconciliationError.pendingChanges) { try f.timer.resume() }
        #expect(f.timer.activeSession == nil)
        #expect(source.status == .paused)
        #expect(source.workPeriods == closed)
        #expect(f.context.hasChanges)
        #expect(f.target.name == "Nova edição")
        try f.projects.update(f.target)
    }

    @Test(arguments: [true, false])
    func failedSaveLeavesLiveTimerAndCyclesAsTheyWere(_ wasRunning: Bool) throws {
        struct Failure: Error {}
        let f = try Fixture()
        let session = Session(project: f.original, date: base, startTime: base,
                              endTime: wasRunning ? nil : time(20), durationSeconds: wasRunning ? 0 : 20,
                              category: .work, status: wasRunning ? .running : .paused)
        try f.sessions.insert(session)
        let repository = SessionRepository(modelContext: f.context, save: { _ in throw Failure() })
        let timer = TimerService(sessionRepository: repository, projectRepository: f.projects,
                                 idleDetectionService: IdleDetectionService(idleThresholdMinutes: 10))
        let periods = session.workPeriods
        let updated = session.updatedAt
        let elapsed = timer.elapsed
        #expect(throws: Failure.self) {
            if wasRunning { try timer.pause() } else { try timer.resume() }
        }
        #expect(timer.isRunning == wasRunning)
        #expect(timer.elapsed == elapsed)
        #expect(session.status == (wasRunning ? .running : .paused))
        #expect(session.workPeriods == periods)
        #expect(session.updatedAt == updated)
        #expect(repository.dataRevision == 0)
        #expect(!f.context.hasChanges)
    }

    @Test func failedPauseRestoresPendingEditsToTheTimerItself() throws {
        struct Failure: Error {}
        let f = try Fixture()
        let session = Session(project: f.original, date: base, startTime: base, category: .work)
        try f.sessions.insert(session)
        let repository = SessionRepository(modelContext: f.context, save: { _ in throw Failure() })
        let timer = TimerService(sessionRepository: repository, projectRepository: f.projects,
                                 idleDetectionService: IdleDetectionService(idleThresholdMinutes: 10))
        session.note = "Edição pendente"
        #expect(throws: Failure.self) { try timer.pause() }
        #expect(timer.activeSession?.id == session.id)
        #expect(session.status == .running)
        #expect(session.note == "Edição pendente")
        #expect(session.endTime == nil)
        #expect(f.context.hasChanges)
        let reader = ModelContext(f.context.container)
        #expect(try reader.fetch(FetchDescriptor<Session>()).first?.note == "")
    }
}
