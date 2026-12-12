import Foundation
import SwiftData

@MainActor
final class DependencyContainer {
    let modelContext: ModelContext

    let projectRepository: ProjectRepositoryProtocol
    let sessionRepository: SessionRepositoryProtocol
    let commentRepository: CommentRepositoryProtocol
    let settingsRepository: SettingsRepositoryProtocol
    let shortcutBindingRepository: ShortcutBindingRepositoryProtocol
    let reportPresetRepository: ReportPresetRepositoryProtocol
    let invoiceRepository: InvoiceRepositoryProtocol

    let validationService: ValidationServiceProtocol
    let idleDetectionService: IdleDetectionServiceProtocol
    let timerService: TimerServiceProtocol
    let exportService: ExportServiceProtocol
    let launchAtLoginService: LaunchAtLoginServiceProtocol
    let shortcutsService: ShortcutsServiceProtocol
    let backupService: BackupServiceProtocol
    let updateService: UpdateServiceProtocol
    let displayModeManager: DisplayModeManager
    let folderSyncService: FolderSyncService
    let activityMonitor: ActivityMonitorService

    init(modelContext: ModelContext) {
        self.modelContext = modelContext

        let projectRepository = ProjectRepository(modelContext: modelContext)
        let sessionRepository = SessionRepository(modelContext: modelContext)
        let commentRepository = CommentRepository(modelContext: modelContext)
        let settingsRepository = SettingsRepository(modelContext: modelContext)
        let shortcutBindingRepository = ShortcutBindingRepository(modelContext: modelContext)
        let reportPresetRepository = ReportPresetRepository(modelContext: modelContext)
        let invoiceRepository = InvoiceRepository(modelContext: modelContext, settingsRepository: settingsRepository)

        self.projectRepository = projectRepository
        self.sessionRepository = sessionRepository
        self.commentRepository = commentRepository
        self.settingsRepository = settingsRepository
        self.shortcutBindingRepository = shortcutBindingRepository
        self.reportPresetRepository = reportPresetRepository
        self.invoiceRepository = invoiceRepository

        let validationService = ValidationService()
        let idleDetectionService = IdleDetectionService(idleThresholdMinutes: 10)

        self.validationService = validationService
        self.idleDetectionService = idleDetectionService
        let timerService = TimerService(
            sessionRepository: sessionRepository,
            projectRepository: projectRepository,
            validationService: validationService,
            idleDetectionService: idleDetectionService
        )
        self.timerService = timerService
        let folderSyncService = FolderSyncService(recordStore: SwiftDataSyncRecordStore(modelContext: modelContext))
        self.folderSyncService = folderSyncService
        let inMemory = modelContext.container.configurations.allSatisfy(\.isStoredInMemoryOnly)
        let activityMonitor = ActivityMonitorService(
            directory: inMemory ? nil : ActivityRepository.localDirectory,
            timer: timerService, projects: projectRepository, sessions: sessionRepository,
            syncRevision: { folderSyncService.dataRevision }
        )
        self.activityMonitor = activityMonitor
        self.exportService = ExportService()
        self.launchAtLoginService = LaunchAtLoginService()
        self.shortcutsService = ShortcutsService(repository: shortcutBindingRepository)
        self.backupService = BackupService(modelContext: modelContext) {
            timerService.refreshAfterImport()
            sessionRepository.notifyImport()
            activityMonitor.assistant.invalidate(clearDismissals: true)
        }
        self.updateService = UpdateService()
        self.displayModeManager = DisplayModeManager(
            settingsRepository: settingsRepository,
            timerService: self.timerService,
            activityMonitor: self.activityMonitor
        )
    }

    static func live() -> DependencyContainer {
        DependencyContainer(modelContext: PersistenceController.shared.mainContext)
    }

    static func preview() -> DependencyContainer {
        DependencyContainer(modelContext: PersistenceController.preview().mainContext)
    }
}
