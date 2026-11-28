import Foundation

@MainActor
@Observable
final class AutoTrimService {
    static let shared = AutoTrimService()

    private let client = HelperClient()
    private var pollTask: Task<Void, Never>?
    private var refreshing = false
    private var revision = 0
    private var repairedRegistrationOnLaunch = false
    var state: SchedulerState?
    var destinations: [ScheduledDestination] = []
    var errorMessage: String?
    var isWorking = false
    var permissionReport: NotificationPermissionReport?
    var notificationMessage: String?
    var isNotificationWorking = false

    var isRunning: Bool { state?.isBusy == true }

    var isRegisteredForCurrentUser: Bool {
        state?.notifications.enabled == true && state?.notifications.recipientUID == getuid()
    }

    var isRegisteredForAnotherUser: Bool {
        guard let state, state.notifications.enabled, let recipient = state.notifications.recipientUID else {
            return false
        }
        return recipient != getuid()
    }

    var isNotificationsEnabled: Bool {
        isRegisteredForCurrentUser && permissionReport?.isAuthorized == true
    }

    var needsMigrationSetup: Bool {
        SettingsStore.shared.trimNotifyOnComplete && !isNotificationsEnabled
    }

    func start() {
        stop()
        pollTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                if self?.repairedRegistrationOnLaunch == false {
                    self?.repairedRegistrationOnLaunch = true
                    await self?.repairRegistrationOnStartupIfNeeded()
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func stop() {
        pollTask?.cancel()
        pollTask = nil
    }

    func refresh() async {
        guard !refreshing, !isWorking else { return }
        refreshing = true
        let requestedRevision = revision
        defer { refreshing = false }
        do {
            let updated = try ScheduleWire.decode(SchedulerState.self, from: await client.scheduleRequest("state"))
            guard requestedRevision == revision else { return }
            receive(updated)
            errorMessage = nil
        } catch {
            guard requestedRevision == revision else { return }
            errorMessage = error.localizedDescription
        }
    }

    func refreshNotificationStatus() async {
        await refresh()
        permissionReport = await NotificationAppService.shared.checkPermission()
    }

    func repairRegistrationOnStartupIfNeeded() async {
        guard let notifications = state?.notifications,
              notifications.enabled,
              notifications.recipientUID == getuid(),
              NotificationAppService.shared.isPersistentInstallLocation else {
            return
        }
        let currentPath = NotificationAppService.shared.parentAppPath
        guard notifications.parentAppPath != currentPath else { return }
        let payload = NotificationRegistrationPayload(enabled: true, parentAppPath: currentPath)
        guard let encoded = try? ScheduleWire.encode(payload) else { return }
        do {
            let response = try await client.scheduleRequest("refreshNotificationPath", payload: encoded)
            let updated = try ScheduleWire.decode(SchedulerState.self, from: response)
            receive(updated)
        } catch {
            DebugLogger.log("AutoTrim registration repair skipped: \(error.localizedDescription)")
        }
    }

    @discardableResult
    func configureNotifications(enabled: Bool) async -> Bool {
        guard !isNotificationWorking else { return false }
        isNotificationWorking = true
        defer { isNotificationWorking = false }
        notificationMessage = nil

        if enabled {
            guard NotificationAppService.shared.isPersistentInstallLocation else {
                notificationMessage =
                    "Move TimeSweep to Applications before enabling background notifications."
                return false
            }
            let report = await NotificationAppService.shared.requestPermission()
            permissionReport = report
            guard report.isAuthorized else {
                notificationMessage = report.detail
                return false
            }
            let payload = NotificationRegistrationPayload(
                enabled: true,
                parentAppPath: NotificationAppService.shared.parentAppPath
            )
            do {
                let encoded = try ScheduleWire.encode(payload)
                let response = try await client.scheduleRequest("configureNotifications", payload: encoded)
                receive(try ScheduleWire.decode(SchedulerState.self, from: response))
                SettingsStore.shared.trimNotifyOnComplete = true
                notificationMessage = "Background notifications are enabled for your account."
                return true
            } catch {
                notificationMessage = error.localizedDescription
                return false
            }
        } else {
            let payload = NotificationRegistrationPayload(enabled: false, parentAppPath: "")
            do {
                let encoded = try ScheduleWire.encode(payload)
                let response = try await client.scheduleRequest("configureNotifications", payload: encoded)
                receive(try ScheduleWire.decode(SchedulerState.self, from: response))
                SettingsStore.shared.trimNotifyOnComplete = false
                notificationMessage = "Background notifications are turned off."
                return true
            } catch {
                notificationMessage = error.localizedDescription
                return false
            }
        }
    }

    func sendTestNotification() async {
        guard !isNotificationWorking else { return }
        isNotificationWorking = true
        defer { isNotificationWorking = false }
        let report = await NotificationAppService.shared.sendTestNotification()
        permissionReport = report
        notificationMessage = report.detail
    }

    func loadDestinations() async {
        do {
            destinations = try ScheduleWire.decode(
                [ScheduledDestination].self, from: await client.scheduleRequest("destinations")
            )
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    @discardableResult
    func save(_ schedule: TrimSchedule) async -> Bool {
        await perform("save", payload: (try? ScheduleWire.encode(schedule)) ?? "")
    }

    func runNow() async { await perform("run") }

    func clearHistory() async { await perform("clear") }

    @discardableResult
    private func perform(_ action: String, payload: String = "") async -> Bool {
        guard !isWorking else { return false }
        isWorking = true
        revision += 1
        defer { isWorking = false }
        do {
            let updated = try ScheduleWire.decode(
                SchedulerState.self, from: await client.scheduleRequest(action, payload: payload)
            )
            receive(updated)
            errorMessage = nil
            return true
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func receive(_ updated: SchedulerState) {
        state = updated
    }
}
