import Foundation
import SwiftData
import Testing
@testable import WorkLog

@MainActor
struct ActivityRepositoryTests {
    let origin = Date(timeIntervalSince1970: 1_800_000_000)
    private func at(_ seconds: TimeInterval) -> Date { origin.addingTimeInterval(seconds) }

    @Test func checkpointsExtendOneRecordAndBoundaryQueriesDoNotDoubleCount() throws {
        let store = try ActivityRepository()
        var sample = ActivityRecord(start: origin, end: at(30), bundleID: "editor", appName: "Code",
                                    category: .development, rating: .productive, projectID: UUID(),
                                    confidence: .veryHigh, userName: "local", computerName: "mac")
        try store.save(sample)
        sample.end = at(60)
        try store.save(sample)
        #expect(try store.records(in: DateInterval(start: at(31), end: at(90))) == [sample])
        #expect(try store.records(in: DateInterval(start: at(-30), end: origin)).isEmpty)
        #expect(try store.records(in: DateInterval(start: at(60), end: at(80))).isEmpty)
        #expect(try store.records(in: DateInterval(start: at(-30), end: at(100))) == [sample])
    }

    @Test func retentionTrimsCrossingRecordsAndClearingPreservesPreferences() throws {
        let store = try ActivityRepository()
        let project = UUID()
        var settings = ActivitySettingsSnapshot()
        settings.preferences.mode = .observer
        settings.identifiers[project] = ProjectIdentifiers(workspaces: ["WorkLog"])
        try store.saveSettings(settings)
        try store.save(ActivityRecord(start: at(-50), end: at(-10), bundleID: "a", appName: "A"))
        try store.save(ActivityRecord(start: at(-10), end: at(30), bundleID: "b", appName: "B"))
        let interval = DateInterval(start: at(-60), end: at(100))
        try store.prune(before: origin)
        let retained = try store.records(in: interval)
        #expect(retained.count == 1)
        #expect(retained.first?.start == origin)
        #expect(retained.first?.end == at(30))
        try store.clear()
        #expect(try store.records(in: interval).isEmpty)
        #expect(try store.loadSettings() == settings)
    }

    @Test func ignoresInvalidRowsAndRejectsCompleteURLsInStorage() throws {
        let store = try ActivityRepository()
        var sample = ActivityRecord(start: origin, end: origin, bundleID: "editor", appName: "Code")
        try store.save(sample)
        sample.end = at(40)
        sample.rating = .ignored
        try store.save(sample)
        let interval = DateInterval(start: origin, end: at(100))
        #expect(try store.records(in: interval).isEmpty)
        sample.rating = .productive
        sample.domain = "https://example.org/document?code=private"
        try store.save(sample)
        let record = try #require(store.records(in: interval).first)
        #expect(record.domain == nil)
    }

    @Test func separateStoreSurvivesRestartWithoutLeakingIntoBackup() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let sample = ActivityRecord(start: origin, end: at(30), bundleID: "com.example.private", appName: "Synthetic")
        try autoreleasepool {
            let disk = try ActivityRepository(directory: directory)
            try disk.save(sample)
            var settings = ActivitySettingsSnapshot()
            settings.preferences.mode = .assistant
            try disk.saveSettings(settings)
        }
        let reopened = try ActivityRepository(directory: directory)
        #expect(try reopened.loadSettings().preferences.mode == .assistant)
        #expect(try reopened.records(in: DateInterval(start: origin, end: at(60))) == [sample])
        let backupURL = directory.appendingPathComponent("backup.json")
        try BackupService(modelContext: makeInMemoryContext()).exportBackup(to: backupURL)
        let json = try String(contentsOf: backupURL, encoding: .utf8)
        #expect(!json.contains("com.example.private"))
        #expect(!json.contains(sample.id.uuidString))
        #expect(try directory.resourceValues(forKeys: [.isExcludedFromBackupKey]).isExcludedFromBackup == true)
    }
}
