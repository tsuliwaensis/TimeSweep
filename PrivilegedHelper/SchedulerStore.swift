import Foundation

struct SchedulerStore: Sendable {
    let directory: URL
    let owner: UInt32

    init(
        directory: URL = URL(fileURLWithPath: "/Library/Application Support/TimeSweep"),
        owner: UInt32 = 0
    ) {
        self.directory = directory
        self.owner = owner
    }

    private var file: URL { directory.appendingPathComponent("schedule.json") }
    private var notificationsFile: URL { directory.appendingPathComponent("notifications.json") }

    private func prepareDirectory() throws {
        let manager = FileManager.default
        if !manager.fileExists(atPath: directory.path) {
            try manager.createDirectory(
                at: directory, withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
        }
        let attributes = try manager.attributesOfItem(atPath: directory.path)
        guard attributes[.type] as? FileAttributeType == .typeDirectory,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == owner,
              (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o700 else {
            throw ScheduleError.message("Schedule storage must be a private directory owned by the helper.")
        }
    }

    func load() throws -> SchedulerState {
        try prepareDirectory()
        guard FileManager.default.fileExists(atPath: file.path) else { return SchedulerState() }
        let attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == owner,
              (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600 else {
            throw ScheduleError.message("Schedule storage has unsafe permissions.")
        }
        let state = try JSONDecoder().decode(SchedulerState.self, from: Data(contentsOf: file))
        try state.schedule.validate()
        return state
    }

    func save(_ state: SchedulerState) throws {
        try prepareDirectory()
        try JSONEncoder().encode(state).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
    }

    func loadNotifications() throws -> NotificationConfiguration {
        try prepareDirectory()
        guard FileManager.default.fileExists(atPath: notificationsFile.path) else {
            return NotificationConfiguration()
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: notificationsFile.path)
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              (attributes[.ownerAccountID] as? NSNumber)?.uint32Value == owner,
              (attributes[.posixPermissions] as? NSNumber)?.intValue == 0o600 else {
            throw ScheduleError.message("Notification storage has unsafe permissions.")
        }
        let configuration = try JSONDecoder().decode(
            NotificationConfiguration.self,
            from: Data(contentsOf: notificationsFile)
        )
        try configuration.validate()
        return configuration
    }

    func saveNotifications(_ configuration: NotificationConfiguration) throws {
        try prepareDirectory()
        try configuration.validate()
        try JSONEncoder().encode(configuration).write(to: notificationsFile, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: notificationsFile.path)
    }
}
