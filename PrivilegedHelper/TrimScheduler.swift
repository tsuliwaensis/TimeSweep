import Foundation

actor TrimScheduler {
    private let store: SchedulerStore
    private let operations: any ScheduledBackupOperating
    private let notifier: any NotificationLaunching
    private var state = SchedulerState()
    private var storageError: String?
    private var notificationError: String?
    private var busy = false
    private var started = false

    init(
        store: SchedulerStore = SchedulerStore(),
        operations: any ScheduledBackupOperating = ScheduledBackupOperations(),
        notifier: any NotificationLaunching = NotificationLauncher()
    ) {
        self.store = store
        self.operations = operations
        self.notifier = notifier
    }

    func load(at date: Date = Date()) {
        guard !started else { return }
        started = true
        do {
            state = try store.load()
            state.recoverInterruptedRun(at: date)
            if state.schedule.enabled && state.nextRun == nil {
                state.nextRun = state.schedule.nextRun(after: date)
            }
            try store.save(state)
        } catch {
            storageError = error.localizedDescription
        }
        loadNotificationConfiguration()
    }

    private func loadNotificationConfiguration() {
        do {
            let loaded = try store.loadNotifications()
            if loaded != NotificationConfiguration() || !state.notifications.enabled {
                state.notifications = loaded
            }
            notificationError = nil
        } catch {
            state.notifications = NotificationConfiguration()
            notificationError = "Notification configuration error: \(error.localizedDescription)"
        }
    }

    func serve() async {
        load()
        while !Task.isCancelled {
            await tick(at: Date())
            try? await Task.sleep(for: .seconds(30))
        }
    }

    func snapshot() throws -> SchedulerState {
        if let storageError { throw ScheduleError.message(storageError) }
        var response = state.sanitized()
        response.isBusy = busy
        response.notificationError = notificationError
        return response
    }

    func destinations() async throws -> [ScheduledDestination] {
        try await operations.destinations()
    }

    func configure(_ schedule: TrimSchedule, at date: Date = Date()) async throws {
        guard !busy else {
            throw ScheduleError.message("A trim is running. Wait for it to finish before changing the schedule.")
        }
        busy = true
        defer { busy = false }
        try schedule.validate()
        if schedule.enabled && (schedule.destinationID != state.schedule.destinationID
                                || schedule.volumeUUID != state.schedule.volumeUUID || !state.schedule.enabled) {
            guard try await operations.destinations().contains(where: {
                $0.id == schedule.destinationID && $0.volumeUUID == schedule.volumeUUID
            }) else {
                throw ScheduleError.message("Connect the selected backup drive before enabling this schedule.")
            }
        }
        var updated = state
        updated.schedule = schedule
        updated.nextRun = schedule.nextRun(after: date)
        try store.save(updated)
        state = updated
        storageError = nil
    }

    func configureNotifications(
        _ request: NotificationRegistrationPayload,
        caller: XPCCallerIdentity
    ) async throws {
        if request.enabled {
            let validatedPath = try await notifier.validateRegistration(
                caller: caller,
                parentAppPath: request.parentAppPath
            )
            let config = NotificationConfiguration(
                enabled: true,
                recipientUID: caller.uid,
                recipientGID: caller.gid,
                parentAppPath: validatedPath
            )
            try store.saveNotifications(config)
            state.notifications = config
            notificationError = nil
            saveNotificationBookkeeping()
        } else {
            await cancelPendingNotifications(reason: "Notifications were disabled.")
            let config = NotificationConfiguration()
            try store.saveNotifications(config)
            state.notifications = config
            notificationError = nil
            saveNotificationBookkeeping()
        }
    }

    func refreshNotificationRegistration(
        _ request: NotificationRegistrationPayload,
        caller: XPCCallerIdentity
    ) async throws {
        guard state.notifications.enabled,
              let recipientUID = state.notifications.recipientUID,
              recipientUID == caller.uid else {
            return
        }
        let validatedPath = try await notifier.validateRegistration(
            caller: caller,
            parentAppPath: request.parentAppPath
        )
        guard validatedPath != state.notifications.parentAppPath else { return }
        var updated = state.notifications
        updated.parentAppPath = validatedPath
        try store.saveNotifications(updated)
        state.notifications = updated
        notificationError = nil
        saveNotificationBookkeeping()
    }

    func disableNotificationsForMaintenance() async {
        await cancelPendingNotifications(reason: "Helper maintenance or uninstallation stopped notification delivery.")
        let cleared = NotificationConfiguration()
        state.notifications = cleared
        do {
            try store.saveNotifications(cleared)
            notificationError = nil
        } catch {
            notificationError = "Could not clear notification settings: \(error.localizedDescription)"
        }
        saveNotificationBookkeeping()
    }

    func clearHistory() throws {
        guard !busy else { throw ScheduleError.message("Wait for the current trim to finish before clearing history.") }
        var updated = try snapshot()
        updated.history = []
        try store.save(updated)
        state.history = []
    }

    func tick(at date: Date) async {
        guard storageError == nil, !busy, state.schedule.enabled,
              let nextRun = state.nextRun, nextRun <= date else { return }
        do {
            try await execute(trigger: "Scheduled", at: date)
        } catch {
            storageError = error.localizedDescription
        }
    }

    func runNow() throws {
        if let storageError { throw ScheduleError.message(storageError) }
        guard state.schedule.enabled else { throw ScheduleError.message("Save an enabled schedule first.") }
        guard !busy else { throw ScheduleError.message("A trim is already running.") }
        try begin(trigger: "Run Now", at: Date())
        Task { await finish(at: Date()) }
    }

    private func execute(trigger: String, at date: Date) async throws {
        try begin(trigger: trigger, at: date)
        await finish(at: date)
    }

    private func begin(trigger: String, at date: Date) throws {
        var updated = state
        updated.nextRun = state.schedule.nextRun(after: date)
        updated.history.insert(ScheduledRun(
            startedAt: date, destinationName: state.schedule.destinationName, trigger: trigger
        ), at: 0)
        updated.history = Array(updated.history.prefix(100))
        try store.save(updated)
        state = updated
        busy = true
    }

    private func finish(at date: Date) async {
        let outcome = await operations.trim(state.schedule, at: date)
        let finishedAt = Date()
        state.history[0].finishedAt = finishedAt
        state.history[0].outcome = outcome.outcome
        state.history[0].deleted = outcome.deleted
        state.history[0].failed = outcome.failed
        state.history[0].detail = outcome.detail
        let runID = state.history[0].id
        let capturedConfig = state.notifications
        if capturedConfig.enabled, capturedConfig.recipientUID != nil {
            state.history[0].notification = NotificationDeliveryRecord(
                status: .pending,
                detail: "Pending notification delivery.",
                updatedAt: finishedAt
            )
        } else {
            state.history[0].notification = NotificationDeliveryRecord(
                status: .disabled,
                detail: "Notifications are disabled.",
                updatedAt: finishedAt
            )
        }
        if outcome.retry {
            let retry = max(date, finishedAt).addingTimeInterval(3_600)
            state.nextRun = min(state.nextRun ?? retry, retry)
        }
        do {
            try store.save(state)
        } catch {
            busy = false
            storageError = "Could not save the trim outcome. Scheduling is paused: \(error.localizedDescription)"
            return
        }
        busy = false
        if capturedConfig.enabled, capturedConfig.recipientUID != nil {
            await deliverNotification(forRunID: runID, configuration: capturedConfig)
        }
    }

    private func deliverNotification(
        forRunID runID: String,
        configuration: NotificationConfiguration
    ) async {
        guard let index = state.history.firstIndex(where: { $0.id == runID }),
              state.history[index].finishedAt != nil,
              state.history[index].outcome != "Interrupted",
              configuration.enabled,
              let recipientUID = configuration.recipientUID else {
            return
        }

        let session = await notifier.sessionState(for: recipientUID)
        if case .inactive(let reason) = session {
            updateNotificationRecord(
                forRunID: runID,
                record: NotificationDeliveryRecord(status: .skipped, detail: reason, updatedAt: Date())
            )
            return
        }

        do {
            try await notifier.validateInstalledBundle(parentAppPath: configuration.parentAppPath)
        } catch {
            updateNotificationRecord(
                forRunID: runID,
                record: NotificationDeliveryRecord(
                    status: .failed,
                    detail: error.localizedDescription,
                    updatedAt: Date()
                )
            )
            return
        }

        let token = UUID().uuidString
        let expiresAt = Date().addingTimeInterval(30)
        updateNotificationRecord(
            forRunID: runID,
            record: NotificationDeliveryRecord(
                status: .pending,
                detail: "Launching notification helper.",
                updatedAt: Date(),
                claimToken: token,
                claimExpiresAt: expiresAt
            )
        )

        do {
            try await notifier.launchDelivery(
                runID: runID,
                claimToken: token,
                configuration: configuration
            )
            finalizeUnacknowledgedRun(runID: runID, launchError: nil)
        } catch {
            finalizeUnacknowledgedRun(runID: runID, launchError: error.localizedDescription)
        }
    }

    private func finalizeUnacknowledgedRun(runID: String, launchError: String?) {
        guard let index = state.history.firstIndex(where: { $0.id == runID }),
              let current = state.history[index].notification else {
            return
        }
        switch current.status {
        case .pending:
            let detail = launchError ?? "Notification helper exited before claiming the run."
            updateNotificationRecord(
                forRunID: runID,
                record: NotificationDeliveryRecord(status: .failed, detail: detail, updatedAt: Date())
            )
        case .claimed:
            let detail = "Notification helper exited before acknowledging submission (delivery status unknown)."
            updateNotificationRecord(
                forRunID: runID,
                record: NotificationDeliveryRecord(status: .failed, detail: detail, updatedAt: Date())
            )
        case .submitted, .skipped, .failed, .disabled:
            if current.claimToken != nil || current.claimExpiresAt != nil {
                updateNotificationRecord(forRunID: runID, record: current.sanitized())
            }
        }
    }

    func claimNotification(
        _ request: NotificationClaimRequest,
        caller: XPCCallerIdentity,
        at date: Date = Date()
    ) throws -> NotificationPayload {
        guard state.notifications.enabled, let recipientUID = state.notifications.recipientUID else {
            throw ScheduleError.message("Background notifications are disabled.")
        }
        guard caller.uid == recipientUID else {
            throw ScheduleError.message("Caller does not match the configured notification recipient.")
        }
        guard let index = state.history.firstIndex(where: { $0.id == request.runID }) else {
            throw ScheduleError.message("Scheduled run was not found.")
        }
        let run = state.history[index]
        guard run.finishedAt != nil, run.outcome != "Interrupted" else {
            throw ScheduleError.message("Run is not eligible for notification delivery.")
        }
        guard let record = run.notification else {
            throw ScheduleError.message("No notification state exists for this run.")
        }
        guard record.status == .pending else {
            throw ScheduleError.message("Notification for this run was already handled.")
        }
        guard let expectedToken = record.claimToken,
              !expectedToken.isEmpty,
              expectedToken == request.claimToken else {
            throw ScheduleError.message("Invalid notification claim token.")
        }
        guard let expiresAt = record.claimExpiresAt, expiresAt > date else {
            updateNotificationRecord(
                forRunID: request.runID,
                record: NotificationDeliveryRecord(
                    status: .failed,
                    detail: "Notification claim expired before delivery.",
                    updatedAt: date
                )
            )
            throw ScheduleError.message("Notification claim token has expired.")
        }
        updateNotificationRecord(
            forRunID: request.runID,
            record: NotificationDeliveryRecord(
                status: .claimed,
                detail: "Claimed by notification helper.",
                updatedAt: date,
                claimToken: expectedToken,
                claimExpiresAt: expiresAt
            )
        )
        return NotificationPayload(run: state.history[index])
    }

    func acknowledgeNotification(
        _ request: NotificationAcknowledgeRequest,
        caller: XPCCallerIdentity,
        at date: Date = Date()
    ) throws {
        guard state.notifications.enabled, let recipientUID = state.notifications.recipientUID else {
            throw ScheduleError.message("Background notifications are disabled.")
        }
        guard caller.uid == recipientUID else {
            throw ScheduleError.message("Caller does not match the configured notification recipient.")
        }
        guard let index = state.history.firstIndex(where: { $0.id == request.runID }),
              let record = state.history[index].notification else {
            throw ScheduleError.message("Scheduled run was not found.")
        }
        guard record.status == .claimed else {
            throw ScheduleError.message("Run notification is not in a claimed state.")
        }
        guard let expectedToken = record.claimToken,
              !expectedToken.isEmpty,
              expectedToken == request.claimToken else {
            throw ScheduleError.message("Invalid notification claim token.")
        }
        guard let expiresAt = record.claimExpiresAt, expiresAt > date else {
            updateNotificationRecord(
                forRunID: request.runID,
                record: NotificationDeliveryRecord(
                    status: .failed,
                    detail: "Notification acknowledgment arrived after claim expired.",
                    updatedAt: date
                )
            )
            throw ScheduleError.message("Notification claim token has expired.")
        }
        let fallbackDetail = request.submitted
            ? "Submitted to Notification Center."
            : "Notification submission failed."
        updateNotificationRecord(
            forRunID: request.runID,
            record: NotificationDeliveryRecord(
                status: request.submitted ? .submitted : .failed,
                detail: request.detail.isEmpty ? fallbackDetail : request.detail,
                updatedAt: date
            )
        )
    }

    private func cancelPendingNotifications(reason: String) async {
        await notifier.cancelAll()
        var changed = false
        let now = Date()
        for index in state.history.indices {
            if let status = state.history[index].notification?.status,
               status == .pending || status == .claimed {
                state.history[index].notification = NotificationDeliveryRecord(
                    status: .failed,
                    detail: reason,
                    updatedAt: now
                )
                changed = true
            }
        }
        if changed {
            saveNotificationBookkeeping()
        }
    }

    private func updateNotificationRecord(forRunID runID: String, record: NotificationDeliveryRecord) {
        guard let index = state.history.firstIndex(where: { $0.id == runID }) else { return }
        state.history[index].notification = record
        saveNotificationBookkeeping()
    }

    private func saveNotificationBookkeeping() {
        do {
            try store.save(state)
        } catch {
            notificationError = "Could not save notification status: \(error.localizedDescription)"
        }
    }

    func deleteManually(_ backups: [[String: String]]) async -> [String: String] {
        guard !busy else {
            return Dictionary(
                backups.map { ($0["id"] ?? "unknown", "A trim is already running. Try again later.") }
            ) { first, _ in first }
        }
        busy = true
        defer { busy = false }
        return await operations.deleteManually(backups)
    }
}
