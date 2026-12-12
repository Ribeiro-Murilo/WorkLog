import Foundation
import SwiftData

/// Esquema próprio, sem relacionamentos com o banco de projetos, apontamentos e faturas.
@Model
final class ActivitySlice {
    #Index<ActivitySlice>([\.end])
    @Attribute(.unique) var id: UUID
    var start: Date
    var end: Date
    var bundleID: String
    var appName: String
    var domain: String?
    var category: String
    var rating: String
    var projectID: UUID?
    var confidence: Int
    var userName: String
    var computerName: String

    init(_ record: ActivityRecord) {
        id = record.id
        start = record.start
        end = record.end
        bundleID = record.bundleID
        appName = record.appName
        domain = record.domain.flatMap(ActivityDomain.normalized)
        category = record.category.rawValue
        rating = record.rating.rawValue
        projectID = record.projectID
        confidence = record.confidence.rawValue
        userName = record.userName
        computerName = record.computerName
    }

    var record: ActivityRecord {
        ActivityRecord(id: id, start: start, end: end, bundleID: bundleID, appName: appName, domain: domain,
                       category: ActivityCategory(rawValue: category) ?? .other,
                       rating: ActivityRating(rawValue: rating) ?? .unclassified,
                       projectID: projectID, confidence: ActivityConfidence(rawValue: confidence) ?? .none,
                       userName: userName, computerName: computerName)
    }
}

@Model
final class ActivityLocalSettings {
    var data: Data

    init(data: Data) { self.data = data }
}

@MainActor
final class ActivityRepository {
    private let context: ModelContext

    static var localDirectory: URL {
        URL.applicationSupportDirectory.appending(path: "WorkLog/Atividades", directoryHint: .isDirectory)
    }

    /// Sem URL, mantém a coleta apenas em memória para testes e pré-visualizações.
    init(directory: URL? = nil) throws {
        let schema = Schema([ActivitySlice.self, ActivityLocalSettings.self])
        let configuration: ModelConfiguration
        if var directory {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try directory.setResourceValues(attributes)
            configuration = ModelConfiguration("Activities", schema: schema,
                                               url: directory.appendingPathComponent("activities.store"),
                                               cloudKitDatabase: .none)
        } else {
            configuration = ModelConfiguration("Activities", schema: schema, isStoredInMemoryOnly: true,
                                               cloudKitDatabase: .none)
        }
        let container = try ModelContainer(for: schema, configurations: [configuration])
        context = ModelContext(container)
        context.autosaveEnabled = false
    }

    func loadSettings() throws -> ActivitySettingsSnapshot {
        guard let settings = try context.fetch(FetchDescriptor<ActivityLocalSettings>()).first else {
            return ActivitySettingsSnapshot()
        }
        var snapshot = try JSONDecoder().decode(ActivitySettingsSnapshot.self, from: settings.data)
        snapshot.preferences = try snapshot.preferences.validated()
        return snapshot
    }

    func saveSettings(_ snapshot: ActivitySettingsSnapshot) throws {
        let data = try JSONEncoder().encode(snapshot)
        if let settings = try context.fetch(FetchDescriptor<ActivityLocalSettings>()).first {
            settings.data = data
        } else {
            context.insert(ActivityLocalSettings(data: data))
        }
        try commit()
    }

    /// Um checkpoint atualiza o mesmo intervalo, sem criar linhas a cada amostra.
    func save(_ record: ActivityRecord) throws {
        guard record.end > record.start, record.rating != .ignored else { return }
        let id = record.id
        let query = FetchDescriptor<ActivitySlice>(predicate: #Predicate { $0.id == id })
        if let slice = try context.fetch(query).first {
            slice.end = max(slice.end, record.end)
        } else {
            context.insert(ActivitySlice(record))
        }
        try commit()
    }

    func records(in interval: DateInterval) throws -> [ActivityRecord] {
        let from = interval.start
        let to = interval.end
        let query = FetchDescriptor<ActivitySlice>(
            predicate: #Predicate { $0.end > from && $0.start < to },
            sortBy: [SortDescriptor(\.start)]
        )
        return try context.fetch(query).map(\.record)
    }

    func prune(before cutoff: Date) throws {
        do {
            try context.delete(model: ActivitySlice.self, where: #Predicate { $0.end <= cutoff })
            let crossing = FetchDescriptor<ActivitySlice>(predicate: #Predicate { $0.start < cutoff && $0.end > cutoff })
            for slice in try context.fetch(crossing) { slice.start = cutoff }
            try commit()
        } catch {
            context.rollback()
            throw error
        }
    }

    func clear() throws {
        try context.delete(model: ActivitySlice.self)
        try commit()
    }

    private func commit() throws {
        do { try context.save() } catch {
            context.rollback()
            throw error
        }
    }
}
