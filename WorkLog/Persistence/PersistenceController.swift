import Foundation
import SwiftData

@MainActor
final class PersistenceController {
    // O processo hospedeiro da suíte não deve restaurar uma sessão real nem iniciar a coleta.
    static let isTestHost: Bool = {
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        return environment["XCTestConfigurationFilePath"] != nil || environment["XCTestBundlePath"] != nil
            || NSClassFromString("XCTestCase") != nil
        #else
        return false
        #endif
    }()
    static let shared = PersistenceController(inMemory: isTestHost)

    let container: ModelContainer
    let migrationNotice: StorageMigrationNotice?

    var mainContext: ModelContext {
        container.mainContext
    }

    private init(inMemory: Bool = false) {
        let schema = Self.schema()
        let configuration = ModelConfiguration(schema: schema, isStoredInMemoryOnly: inMemory, cloudKitDatabase: .none)

        do {
            let container = try ModelContainer(for: schema, configurations: [configuration])
            self.container = container
            migrationNotice = inMemory
                ? nil
                : LegacyStorageMigrator().migrateIfNeeded(
                    destinationContext: container.mainContext,
                    schema: schema
                )
        } catch {
            fatalError("Não foi possível criar o ModelContainer: \(error)")
        }
    }

    static func schema() -> Schema {
        Schema([
            Project.self,
            Session.self,
            Comment.self,
            AppSettings.self,
            ShortcutBinding.self,
            ReportPreset.self,
            Invoice.self,
            FolderSyncMetadata.self,
        ])
    }

    static func preview() -> PersistenceController {
        PersistenceController(inMemory: true)
    }
}
