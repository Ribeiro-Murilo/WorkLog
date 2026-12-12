import Foundation
import SwiftData
import Testing
@testable import WorkLog

@Suite(.serialized) @MainActor
struct BackupServiceTests {
    @Test(arguments: [true, false])
    func importRejectsTwoRunningTimersInArchiveOrMergedWithLocalData(_ bothInArchive: Bool) throws {
        let context = try makeSyncRecordContext()
        let project = Project(name: "Local", client: "Acme", dailyRate: 100, category: .work)
        let running = Session(project: project, date: .now, startTime: .now, category: .work)
        context.insert(project)
        context.insert(running)
        try context.save()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        var imports = 0
        let service = BackupService(modelContext: context) { imports += 1 }
        try service.exportBackup(to: url)
        var archive = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var projects = try #require(archive["projects"] as? [[String: Any]])
        projects[0]["name"] = "Não aplicar"
        archive["projects"] = projects
        let sessions = try #require(archive["sessions"] as? [[String: Any]])
        var other = sessions[0]
        other["id"] = UUID().uuidString
        archive["sessions"] = bothInArchive ? sessions + [other] : [other]
        try JSONSerialization.data(withJSONObject: archive).write(to: url)

        #expect(throws: (any Error).self) { try service.importBackup(from: url) }
        #expect(try context.fetch(FetchDescriptor<Session>()).map(\.id) == [running.id])
        #expect(project.name == "Local")
        #expect(running.status == .running)
        #expect(!context.hasChanges)
        #expect(imports == 0)
    }

    @Test func successfulMergeNotifiesOnlyAfterSavingAndRefreshesTheActiveTimer() throws {
        let context = try makeSyncRecordContext()
        let projects = ProjectRepository(modelContext: context)
        let sessions = SessionRepository(modelContext: context)
        let timer = TimerService(sessionRepository: sessions, projectRepository: projects,
                                 idleDetectionService: IdleDetectionService(idleThresholdMinutes: 10))
        let first = Project(name: "Primeiro", client: "Acme", dailyRate: 100, category: .work)
        let second = Project(name: "Segundo", client: "Acme", dailyRate: 100, category: .work)
        try projects.insert(first)
        try projects.insert(second)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        let stopped = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer {
            try? FileManager.default.removeItem(at: url)
            try? FileManager.default.removeItem(at: stopped)
        }
        var imports = 0
        let service = BackupService(modelContext: context) {
            #expect(!context.hasChanges)
            imports += 1
            timer.refreshAfterImport()
            sessions.notifyImport()
        }
        try timer.start(project: first)
        let original = try #require(timer.activeSession)
        try timer.start(project: second)
        let replacement = try #require(timer.activeSession)
        try service.exportBackup(to: url)
        try timer.stop()
        try service.exportBackup(to: stopped)
        try timer.resume(project: first)
        #expect(timer.activeSession?.id == original.id)
        #expect(imports == 0)
        let revision = sessions.dataRevision

        // O arquivo substitui o timer local por uma pausa e ativa o outro no mesmo merge.
        try service.importBackup(from: url)
        #expect(imports == 1)
        #expect(sessions.dataRevision == revision + 1)
        #expect(timer.activeSession?.id == replacement.id)
        #expect(timer.activeProject?.id == second.id)
        #expect(try sessions.fetchAll(for: nil).filter { $0.status == .running }.count == 1)
        try service.importBackup(from: stopped)
        #expect(imports == 2)
        #expect(sessions.dataRevision == revision + 2)
        #expect(timer.activeSession == nil)
        #expect(timer.activeProject == nil)
        #expect(timer.elapsed == 0)
        #expect(try sessions.fetchActiveSession() == nil)
    }

    @Test func exportWritesVersionThreeWithExplicitBaseCurrencies() throws {
        let context = try makeSyncRecordContext()
        context.insert(Project(name: "Local", client: "Acme", dailyRate: 100, category: .work))
        context.insert(Invoice(number: 1, client: "Acme", periodStart: .now, periodEnd: .now, lineItems: []))
        try context.save()

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try BackupService(modelContext: context).exportBackup(to: url)

        let archive = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        #expect(archive["formatVersion"] as? Int == 3)
        let projects = try #require(archive["projects"] as? [[String: Any]])
        let invoices = try #require(archive["invoices"] as? [[String: Any]])
        #expect(projects.first?["currencyCode"] as? String == "BRL")
        #expect(invoices.first?["currencyCode"] as? String == "BRL")
    }

    @Test func backupRoundTripsPausedAndRunningWorkPeriodsWithoutAddingSessions() throws {
        let context = try makeSyncRecordContext()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let paused = Session(project: nil, date: start, startTime: start, endTime: start.addingTimeInterval(50), durationSeconds: 30, note: "preserved", category: .work, status: .paused)
        paused.workPeriods = [
            SessionWorkPeriod(start: start, end: start.addingTimeInterval(10)),
            SessionWorkPeriod(start: start.addingTimeInterval(30), end: start.addingTimeInterval(50))
        ]
        let running = Session(project: nil, date: start, startTime: start, durationSeconds: 10, category: .work)
        running.workPeriods = [
            SessionWorkPeriod(start: start, end: start.addingTimeInterval(10)),
            SessionWorkPeriod(start: start.addingTimeInterval(30), end: nil)
        ]
        context.insert(paused)
        context.insert(running)
        try context.save()
        let pausedID = paused.id
        let runningID = running.id
        let expected = [paused.id: paused.workPeriods, running.id: running.workPeriods]
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let service = BackupService(modelContext: context)
        try service.exportBackup(to: url)
        try context.delete(model: Session.self)
        try context.save()
        try service.importBackup(from: url)
        try service.importBackup(from: url)

        let sessions = try context.fetch(FetchDescriptor<Session>())
        #expect(sessions.count == 2)
        #expect(Dictionary(uniqueKeysWithValues: sessions.map { ($0.id, $0.workPeriods) }) == expected)
        #expect(sessions.first(where: { $0.id == pausedID })?.durationSeconds == 30)
        #expect(sessions.first(where: { $0.id == pausedID })?.note == "preserved")
        #expect(sessions.first(where: { $0.id == runningID })?.status == .running)
    }

    @Test func versionTwoBackupWithoutWorkPeriodsStillImports() throws {
        let context = try makeSyncRecordContext()
        let start = Date(timeIntervalSinceReferenceDate: 100)
        let original = Session(project: nil, date: start, startTime: start, endTime: start.addingTimeInterval(10), durationSeconds: 10, category: .work, status: .completed)
        let originalID = original.id
        context.insert(Project(name: "Legacy project", client: "Acme", dailyRate: 50, category: .work))
        context.insert(Invoice(number: 1, client: "Acme", periodStart: start, periodEnd: start, lineItems: []))
        context.insert(original)
        try context.save()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let service = BackupService(modelContext: context)
        try service.exportBackup(to: url)
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        object["formatVersion"] = 2
        for section in ["projects", "invoices"] {
            var records = try #require(object[section] as? [[String: Any]])
            records[0].removeValue(forKey: "currencyCode")
            object[section] = records
        }
        var sessions = try #require(object["sessions"] as? [[String: Any]])
        sessions[0].removeValue(forKey: "workPeriodsData")
        object["sessions"] = sessions
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        try context.delete(model: Session.self)
        try context.delete(model: Project.self)
        try context.delete(model: Invoice.self)
        try context.save()
        try service.importBackup(from: url)

        let restored = try #require(context.fetch(FetchDescriptor<Session>()).first)
        #expect(restored.id == originalID)
        #expect(restored.workPeriodsData == nil)
        #expect(restored.workPeriods == [SessionWorkPeriod(start: start, end: start.addingTimeInterval(10))])
        #expect(restored.durationSeconds == 10)
        #expect(try context.fetch(FetchDescriptor<Project>()).first?.currency == .brl)
        #expect(try context.fetch(FetchDescriptor<Invoice>()).first?.currency == .brl)
    }

    @Test func completeBackupRoundTripsAllEntitiesAndPreservesIDsOnRepeatedImport() throws {
        let context = try makeSyncRecordContext()
        let project = Project(name: "All", client: "Client", dailyRate: 123, currency: .usd, category: .work)
        context.insert(project)
        context.insert(Session(project: project, date: .now, startTime: .now, category: .work))
        context.insert(WorkLog.Comment(text: "body", author: "who", project: project))
        context.insert(ReportPreset(name: "Preset", columns: [], grouping: .detailed))
        context.insert(Invoice(number: 8, client: "Client", periodStart: .now, periodEnd: .now, lineItems: [InvoiceLineItem(date: .now, projectName: "Snapshot", durationSeconds: 10, value: 42)], currency: .eur))
        let settings = AppSettings(launchAtLogin: false, idleTimeoutMinutes: 25, invoiceIssuerName: "Issuer")
        settings.includeLogoInPDF = true; settings.lastInvoiceNumber = 20
        context.insert(settings)
        context.insert(ShortcutBinding(action: .pauseTimer, keyCombo: KeyCombo(keyCode: 9, modifiers: 12)))
        try context.save()
        let service = BackupService(modelContext: context)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try service.exportBackup(to: url)
        let first = try Data(contentsOf: url)
        let projectID = project.id
        try context.delete(model: Session.self); try context.delete(model: WorkLog.Comment.self); try context.delete(model: Project.self)
        try context.delete(model: ReportPreset.self); try context.delete(model: Invoice.self)
        try context.delete(model: AppSettings.self); try context.delete(model: ShortcutBinding.self)
        try context.save()
        try service.importBackup(from: url); try service.importBackup(from: url)
        #expect(try context.fetch(FetchDescriptor<Project>()).count == 1)
        #expect(try context.fetch(FetchDescriptor<Project>()).first?.id == projectID)
        #expect(try context.fetch(FetchDescriptor<Project>()).first?.currency == .usd)
        #expect(try context.fetch(FetchDescriptor<Session>()).first?.status == .running)
        #expect(try context.fetch(FetchDescriptor<WorkLog.Comment>()).count == 1)
        #expect(try context.fetch(FetchDescriptor<ReportPreset>()).count == 1)
        #expect(try context.fetch(FetchDescriptor<Invoice>()).first?.lineItems.first?.projectName == "Snapshot")
        #expect(try context.fetch(FetchDescriptor<Invoice>()).first?.currency == .eur)
        #expect(try context.fetch(FetchDescriptor<ShortcutBinding>()).count == 1)
        #expect(try context.fetch(FetchDescriptor<AppSettings>()).first?.includeLogoInPDF == true)
        #expect(try context.fetch(FetchDescriptor<AppSettings>()).first?.lastInvoiceNumber == 20)
        #expect(!first.isEmpty)
    }

    @Test(arguments: ["projects", "invoices"])
    func versionThreeRejectsInvalidCurrencyBeforeChangingData(_ section: String) throws {
        let context = try makeSyncRecordContext()
        context.insert(Project(name: "Original", client: "Acme", dailyRate: 50, currency: .usd, category: .work))
        context.insert(Invoice(number: 1, client: "Acme", periodStart: .now, periodEnd: .now, lineItems: [], currency: .eur))
        try context.save()
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        let service = BackupService(modelContext: context)
        try service.exportBackup(to: url)
        let original = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])

        let invalidValues: [Any?] = [nil, NSNull(), "GBP", "usd", 123]
        for currency in invalidValues {
            var archive = original
            var records = try #require(archive[section] as? [[String: Any]])
            records[0]["currencyCode"] = currency
            archive[section] = records
            var projects = try #require(archive["projects"] as? [[String: Any]])
            projects[0]["name"] = "Do not apply"
            archive["projects"] = projects
            try JSONSerialization.data(withJSONObject: archive).write(to: url)
            #expect(throws: (any Error).self) { try service.importBackup(from: url) }
            #expect(try context.fetch(FetchDescriptor<Project>()).first?.name == "Original")
            #expect(try context.fetch(FetchDescriptor<Invoice>()).first?.currency == .eur)
        }
    }

    @Test func malformedRelationshipRollsBackArchiveAndFutureFormatIsRejected() throws {
        let context = try makeSyncRecordContext()
        let project = Project(name: "Original", client: "", dailyRate: 1, category: .work)
        context.insert(project)
        context.insert(Session(project: project, date: .now, startTime: .now, category: .work, status: .completed))
        try context.save()
        let service = BackupService(modelContext: context)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try service.exportBackup(to: url)
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
        var projects = try #require(object["projects"] as? [[String: Any]])
        projects[0]["name"] = "Must rollback"; object["projects"] = projects
        var sessions = try #require(object["sessions"] as? [[String: Any]])
        sessions[0]["projectId"] = UUID().uuidString; object["sessions"] = sessions
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        #expect(throws: (any Error).self) { try service.importBackup(from: url) }
        #expect(try context.fetch(FetchDescriptor<Project>()).first?.name == "Original")
        object["formatVersion"] = 999
        try JSONSerialization.data(withJSONObject: object).write(to: url)
        #expect(throws: (any Error).self) { try service.importBackup(from: url) }
        #expect(try context.fetch(FetchDescriptor<Project>()).count == 1)
    }

    @Test func archiveSettingsReplaceEffectivePreferencesAndCounterNeverDecreases() throws {
        let context = try makeSyncRecordContext()
        let archived = AppSettings(launchAtLogin: false, idleTimeoutMinutes: 99)
        archived.lastInvoiceNumber = 10
        context.insert(archived); try context.save()
        let archivedID = archived.id
        let service = BackupService(modelContext: context)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try service.exportBackup(to: url)
        context.delete(archived)
        let local = AppSettings(); local.lastInvoiceNumber = 50
        context.insert(local); try context.save()
        try service.importBackup(from: url)
        let all = try context.fetch(FetchDescriptor<AppSettings>())
        #expect(all.count == 1)
        #expect(all.first?.id == archivedID)
        #expect(all.first?.idleTimeoutMinutes == 99)
        #expect(all.first?.lastInvoiceNumber == 50)
    }

    @Test func legacyBackupPreservesProjectAndSessionIDs() throws {
        let context = try makeSyncRecordContext()
        let projectID = UUID(), sessionID = UUID()
        let data = """
        {"exportedAt":"2026-10-01T00:00:00Z","projects":[{"id":"\(projectID)","name":"Old","client":"Acme","dailyRate":1,"category":"work","tags":[],"descriptionText":"","status":"active","isArchived":false,"isFavorite":true}],"sessions":[{"id":"\(sessionID)","projectId":"\(projectID)","date":"2026-10-01T00:00:00Z","startTime":"2026-10-01T00:00:00Z","durationSeconds":10,"note":"Old","category":"work","status":"completed"}]}
        """.data(using: .utf8)!
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".json")
        defer { try? FileManager.default.removeItem(at: url) }
        try data.write(to: url)
        let service = BackupService(modelContext: context)
        try service.importBackup(from: url); try service.importBackup(from: url)
        #expect(try context.fetch(FetchDescriptor<Project>()).count == 1)
        #expect(try context.fetch(FetchDescriptor<Project>()).first?.id == projectID)
        #expect(try context.fetch(FetchDescriptor<Project>()).first?.currency == .brl)
        #expect(try context.fetch(FetchDescriptor<Session>()).first?.id == sessionID)
        #expect(try context.fetch(FetchDescriptor<Session>()).first?.project?.id == projectID)
    }
}
