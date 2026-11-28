import AppKit
import Foundation

private let notifyDestID = "11111111-1111-1111-1111-111111111111"
private let notifyVolUUID = "22222222-2222-2222-2222-222222222222"
private let notifyDestination = ScheduledDestination(
    id: notifyDestID,
    name: "Time Machine Disk",
    volumeUUID: notifyVolUUID,
    mountPoint: "/Volumes/NotifyTestDrive"
)

private func notifySchedule() -> TrimSchedule {
    var value = TrimSchedule()
    value.enabled = true
    value.destinationID = notifyDestID
    value.volumeUUID = notifyVolUUID
    value.destinationName = "Time Machine Disk"
    value.timeZoneIdentifier = "UTC"
    return value
}

private actor SimulatedBackupOps: ScheduledBackupOperating {
    var outcome = ScheduledOutcome(outcome: "Completed", detail: "3 deleted, 0 failed.", deleted: 3, failed: 0)
    var delayMs = 0

    func setOutcome(_ updated: ScheduledOutcome) {
        outcome = updated
    }

    func setDelay(_ ms: Int) {
        delayMs = ms
    }

    func destinations() async throws -> [ScheduledDestination] {
        [notifyDestination]
    }

    func trim(_ schedule: TrimSchedule, at date: Date) async -> ScheduledOutcome {
        if delayMs > 0 {
            try? await Task.sleep(for: .milliseconds(delayMs))
        }
        return outcome
    }

    func deleteManually(_ backups: [[String: String]]) async -> [String: String] {
        Dictionary(backups.map { ($0["id"] ?? "manual", "") }) { first, _ in first }
    }
}

private actor SimulatedNotificationLauncher: NotificationLaunching {
    enum DeliveryBehavior: Sendable {
        case claimAndSubmit
        case claimAndDeny(String)
        case claimWithoutAcknowledge
        case exitWithoutClaim
        case launchFailure(String)
        case timeout
        case duplicateClaimAndSubmit
        case wrongRecipientClaim(UInt32)
    }

    var session: NotificationSessionState = .activeGUI
    var registrationValid = true
    var bundleValid = true
    var behavior: DeliveryBehavior = .claimAndSubmit
    var launchDelayMs = 0
    var launchedRunIDs: [String] = []
    var activeDeliveries = 0
    var maxConcurrentDeliveries = 0
    var cancelledCount = 0
    weak var scheduler: TrimScheduler?

    func attach(scheduler: TrimScheduler) {
        self.scheduler = scheduler
    }

    func setSession(_ updated: NotificationSessionState) {
        session = updated
    }

    func setBundleValid(_ valid: Bool) {
        bundleValid = valid
    }

    func setBehavior(_ updated: DeliveryBehavior) {
        behavior = updated
    }

    func setLaunchDelay(_ ms: Int) {
        launchDelayMs = ms
    }

    func validateRegistration(caller: XPCCallerIdentity, parentAppPath: String) async throws -> String {
        guard caller.uid > 0 else {
            throw ScheduleError.message("Invalid recipient UID.")
        }
        guard NotificationConfiguration.isPersistentAppLocation(parentAppPath) else {
            throw ScheduleError.message("Non-persistent application path rejected.")
        }
        guard registrationValid else {
            throw ScheduleError.message("Simulated registration validation failure.")
        }
        return parentAppPath
    }

    func validateInstalledBundle(parentAppPath: String) async throws {
        guard NotificationConfiguration.isPersistentAppLocation(parentAppPath), bundleValid else {
            throw ScheduleError.message("Registered application bundle is missing or invalid.")
        }
    }

    func sessionState(for recipientUID: UInt32) async -> NotificationSessionState {
        session
    }

    func launchDelivery(
        runID: String,
        claimToken: String,
        configuration: NotificationConfiguration
    ) async throws {
        launchedRunIDs.append(runID)
        activeDeliveries += 1
        if activeDeliveries > maxConcurrentDeliveries {
            maxConcurrentDeliveries = activeDeliveries
        }
        defer { activeDeliveries -= 1 }

        if launchDelayMs > 0 {
            try? await Task.sleep(for: .milliseconds(launchDelayMs))
        }

        let caller = XPCCallerIdentity(
            uid: configuration.recipientUID ?? 0,
            gid: configuration.recipientGID ?? 0,
            pid: 100
        )

        switch behavior {
        case .claimAndSubmit:
            guard let scheduler else { return }
            _ = try await scheduler.claimNotification(
                NotificationClaimRequest(runID: runID, claimToken: claimToken),
                caller: caller
            )
            try await scheduler.acknowledgeNotification(
                NotificationAcknowledgeRequest(
                    runID: runID,
                    claimToken: claimToken,
                    submitted: true,
                    detail: "Submitted to Notification Center."
                ),
                caller: caller
            )
        case .claimAndDeny(let reason):
            guard let scheduler else { return }
            _ = try await scheduler.claimNotification(
                NotificationClaimRequest(runID: runID, claimToken: claimToken),
                caller: caller
            )
            try await scheduler.acknowledgeNotification(
                NotificationAcknowledgeRequest(
                    runID: runID,
                    claimToken: claimToken,
                    submitted: false,
                    detail: reason
                ),
                caller: caller
            )
        case .claimWithoutAcknowledge:
            guard let scheduler else { return }
            _ = try await scheduler.claimNotification(
                NotificationClaimRequest(runID: runID, claimToken: claimToken),
                caller: caller
            )
        case .exitWithoutClaim:
            return
        case .launchFailure(let message):
            throw ScheduleError.message(message)
        case .timeout:
            throw ScheduleError.message("Notification helper launch timed out.")
        case .duplicateClaimAndSubmit:
            guard let scheduler else { return }
            _ = try await scheduler.claimNotification(
                NotificationClaimRequest(runID: runID, claimToken: claimToken),
                caller: caller
            )
            do {
                _ = try await scheduler.claimNotification(
                    NotificationClaimRequest(runID: runID, claimToken: claimToken),
                    caller: caller
                )
                fail("duplicate claim must be rejected")
            } catch {
                pass("duplicate claim rejected while run is already claimed")
            }
            try await scheduler.acknowledgeNotification(
                NotificationAcknowledgeRequest(
                    runID: runID,
                    claimToken: claimToken,
                    submitted: true,
                    detail: "Submitted once."
                ),
                caller: caller
            )
        case .wrongRecipientClaim(let wrongUID):
            guard let scheduler else { return }
            let wrongCaller = XPCCallerIdentity(uid: wrongUID, gid: 20, pid: 101)
            _ = try await scheduler.claimNotification(
                NotificationClaimRequest(runID: runID, claimToken: claimToken),
                caller: wrongCaller
            )
        }
    }

    func cancelAll() async {
        cancelledCount += 1
    }
}

private func testPayloadConstructionForTerminalOutcomes() {
    let outcomes: [(String, Int, Int, String)] = [
        ("Completed", 0, 0, "No eligible backups."),
        ("Completed", 4, 0, "4 deleted, 0 failed."),
        ("Partial failure", 2, 1, "2 deleted, 1 failed. /private/path/error"),
        ("Failed", 0, 2, "0 deleted, 2 failed. /Volumes/Secret/Path"),
        ("Skipped", 0, 0, "Selected backup drive unavailable."),
        ("Deferred", 1, 0, "Time Machine started a backup.")
    ]

    for (outcome, deleted, failedCount, detail) in outcomes {
        var run = ScheduledRun(
            startedAt: Date(),
            finishedAt: Date(),
            destinationName: "Backup Vault",
            trigger: "Scheduled",
            outcome: outcome,
            deleted: deleted,
            failed: failedCount,
            detail: detail
        )
        let payload = NotificationPayload(run: run)
        assertEqual(payload.runID, run.id, "notification identifier matches run UUID for \(outcome)")
        assertContains(payload.title, outcome, "notification title includes outcome \(outcome)")
        assertContains(payload.body, "Backup Vault", "notification body includes destination for \(outcome)")
        assertContains(
            payload.body,
            "\(deleted) deleted, \(failedCount) failed",
            "notification body includes counts for \(outcome)"
        )
        assertFalse(
            payload.body.contains("/Volumes/Secret/Path") || payload.body.contains("/private/path/error"),
            "notification body omits detailed file paths/errors for \(outcome)"
        )
        run.destinationName = ""
        assertEqual(NotificationPayload(run: run).destinationName, "Time Machine", "fallback destination name")
    }
}

private func testPersistentLocationAndVersionValidation() {
    assertTrue(
        NotificationConfiguration.isPersistentAppLocation("/Applications/TimeSweep.app"),
        "Applications path accepted"
    )
    assertTrue(
        NotificationConfiguration.isPersistentAppLocation("/Users/rhpt/Applications/TimeSweep.app"),
        "user Applications path accepted"
    )
    assertFalse(
        NotificationConfiguration.isPersistentAppLocation("/Volumes/TimeSweep/TimeSweep.app"),
        "DMG volume path rejected"
    )
    assertFalse(
        NotificationConfiguration.isPersistentAppLocation(
            "/private/var/folders/xx/yy/T/AppTranslocation/123/d/TimeSweep.app"
        ),
        "Gatekeeper translocated path rejected"
    )
    assertFalse(
        NotificationConfiguration.isPersistentAppLocation("/tmp/TimeSweep.app"),
        "/tmp path rejected"
    )
    assertFalse(
        NotificationConfiguration.isPersistentAppLocation("/Applications/../tmp/TimeSweep.app"),
        "parent traversal path rejected"
    )
    assertFalse(ScheduleWire.supportsNotifications("1.0"), "helper 1.0 does not support notifications")
    assertFalse(ScheduleWire.supportsNotifications("2.0"), "helper 2.0 does not support notifications")
    assertFalse(ScheduleWire.supportsNotifications("2.1"), "helper 2.1 does not support notifications")
    assertTrue(ScheduleWire.supportsNotifications("2.2"), "helper 2.2 supports notifications")
    assertTrue(ScheduleWire.supportsMonthlyScheduling("2.1"), "helper 2.1 still supports monthly scheduling")
    assertTrue(ScheduleWire.needsHelperUpdate(installedVersion: "2.1"), "helper 2.1 offers update for 2.3")
    assertFalse(
        ScheduleWire.needsHelperUpdate(installedVersion: ScheduleWire.helperVersion),
        "current helper is up to date"
    )
}

private func testLegacyPersistenceAndRestartRecovery() throws {
    let legacyRunJSON = """
    {
      "schedule": {
        "enabled": false,
        "frequency": "Daily",
        "hour": 9,
        "minute": 0,
        "weekday": 1,
        "dayOfMonth": 1,
        "timeZoneIdentifier": "UTC",
        "retentionValue": 90,
        "retentionUnit": "Days",
        "destinationID": "",
        "volumeUUID": "",
        "destinationName": ""
      },
      "history": [
        {
          "id": "33333333-3333-3333-3333-333333333333",
          "startedAt": 1000,
          "finishedAt": 1010,
          "destinationName": "Legacy Disk",
          "trigger": "Scheduled",
          "outcome": "Completed",
          "deleted": 1,
          "failed": 0,
          "detail": "1 deleted, 0 failed."
        }
      ],
      "isBusy": false
    }
    """
    let decoded = try JSONDecoder().decode(SchedulerState.self, from: Data(legacyRunJSON.utf8))
    assertFalse(decoded.notifications.enabled, "legacy state defaults notifications to disabled")
    assertNil(decoded.history.first?.notification, "legacy historical run has nil notification record")

    var state = SchedulerState()
    state.history = [
        ScheduledRun(
            id: UUID().uuidString,
            startedAt: Date(),
            finishedAt: nil,
            destinationName: "Disk",
            trigger: "Scheduled",
            outcome: "Running",
            notification: NotificationDeliveryRecord(status: .pending, detail: "Pending")
        ),
        ScheduledRun(
            id: UUID().uuidString,
            startedAt: Date(),
            finishedAt: Date(),
            destinationName: "Disk",
            trigger: "Scheduled",
            outcome: "Completed",
            notification: NotificationDeliveryRecord(
                status: .claimed,
                detail: "Claimed",
                claimToken: "secret-token",
                claimExpiresAt: Date().addingTimeInterval(30)
            )
        )
    ]
    state.recoverInterruptedRun(at: Date())
    assertEqual(state.history[0].outcome, "Interrupted", "unfinished run marked Interrupted")
    assertEqual(
        state.history[0].notification?.status,
        .skipped,
        "interrupted run never emits speculative notification"
    )
    assertEqual(
        state.history[1].notification?.status,
        .failed,
        "stranded claimed notification marked failed on helper restart instead of replaying backlog"
    )
    assertNil(state.history[1].notification?.claimToken, "claim token cleared on restart recovery")
}

private func testDeliveryLifecycleAndFailureModes() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SchedulerStore(directory: directory, owner: getuid())
    let backups = SimulatedBackupOps()
    let launcher = SimulatedNotificationLauncher()
    let scheduler = TrimScheduler(store: store, operations: backups, notifier: launcher)
    await launcher.attach(scheduler: scheduler)
    await scheduler.load()

    let start = ISO8601DateFormatter().date(from: "2027-01-01T08:00:00Z") ?? Date()
    try await scheduler.configure(notifySchedule(), at: start)

    // 1. Disabled notifications
    var due = ISO8601DateFormatter().date(from: "2027-01-01T09:00:00Z") ?? Date()
    await scheduler.tick(at: due)
    assertEqual(
        try await scheduler.snapshot().history.first?.notification?.status,
        .disabled,
        "disabled preference records Disabled notification status"
    )
    assertEqual(await launcher.launchedRunIDs.count, 0, "disabled preference does not launch notifier")

    // 2. Enable notifications for user 501; verify editing schedule retention does not alter recipient
    let user501 = XPCCallerIdentity(uid: 501, gid: 20, pid: 42)
    try await scheduler.configureNotifications(
        NotificationRegistrationPayload(
            enabled: true,
            parentAppPath: "/Applications/TimeSweep.app"
        ),
        caller: user501
    )
    var updatedSchedule = notifySchedule()
    updatedSchedule.retentionValue = 45
    try await scheduler.configure(updatedSchedule, at: due)
    assertEqual(
        try await scheduler.snapshot().notifications.recipientUID,
        501,
        "editing schedule retention preserves notification recipient ownership"
    )

    // 3. Successful delivery + duplicate claim prevention + zero-deletion run coverage
    await backups.setOutcome(ScheduledOutcome(outcome: "Completed", detail: "No eligible backups.", deleted: 0))
    await launcher.setBehavior(.duplicateClaimAndSubmit)
    due = due.addingTimeInterval(86_400)
    await scheduler.tick(at: due)
    let submittedRun = try await scheduler.snapshot().history.first
    assertEqual(submittedRun?.notification?.status, .submitted, "zero-deletion completed run submits notification")
    assertNil(submittedRun?.notification?.claimToken, "sanitized snapshot never exposes claim token")

    // 4. Logged-out / fast-user-switch skips without queuing
    await launcher.setSession(.inactive("Configured recipient is not the active console user."))
    due = due.addingTimeInterval(86_400)
    await scheduler.tick(at: due)
    assertEqual(
        try await scheduler.snapshot().history.first?.notification?.status,
        .skipped,
        "logged-out or fast-user-switched session skips notification"
    )
    await launcher.setSession(.activeGUI)

    // 5. Missing/relocated bundle records notification failure while trim succeeds, and startup refresh repairs path
    await launcher.setBundleValid(false)
    due = due.addingTimeInterval(86_400)
    await scheduler.tick(at: due)
    let missingBundleRun = try await scheduler.snapshot().history.first
    assertEqual(missingBundleRun?.outcome, "Completed", "trim still succeeds when bundle is relocated")
    assertEqual(missingBundleRun?.notification?.status, .failed, "missing bundle records failed notification")
    await launcher.setBundleValid(true)
    try await scheduler.refreshNotificationRegistration(
        NotificationRegistrationPayload(
            enabled: true,
            parentAppPath: "/Users/rhpt/Applications/TimeSweep.app"
        ),
        caller: user501
    )
    assertEqual(
        try await scheduler.snapshot().notifications.parentAppPath,
        "/Users/rhpt/Applications/TimeSweep.app",
        "reopening app from new persistent path repairs registration for recipient"
    )

    // 6. Another user opening the app cannot hijack registration via refreshNotificationRegistration
    let user502 = XPCCallerIdentity(uid: 502, gid: 20, pid: 99)
    try await scheduler.refreshNotificationRegistration(
        NotificationRegistrationPayload(
            enabled: true,
            parentAppPath: "/Applications/TimeSweep.app"
        ),
        caller: user502
    )
    assertEqual(
        try await scheduler.snapshot().notifications.recipientUID,
        501,
        "refresh from another user never transfers notification ownership"
    )

    // 7. Permission denial / revocation
    await launcher.setBehavior(.claimAndDeny("Notifications are disabled in System Settings."))
    due = due.addingTimeInterval(86_400)
    await scheduler.tick(at: due)
    assertEqual(
        try await scheduler.snapshot().history.first?.notification?.status,
        .failed,
        "permission denial records failed notification without prompting"
    )

    // 8. Crash before claiming vs crash after claiming (between submission and acknowledgment)
    await launcher.setBehavior(.exitWithoutClaim)
    due = due.addingTimeInterval(86_400)
    await scheduler.tick(at: due)
    assertEqual(
        try await scheduler.snapshot().history.first?.notification?.status,
        .failed,
        "crash before claiming run records failed notification"
    )

    await launcher.setBehavior(.claimWithoutAcknowledge)
    due = due.addingTimeInterval(86_400)
    await scheduler.tick(at: due)
    let ambiguousRun = try await scheduler.snapshot().history.first
    assertEqual(ambiguousRun?.notification?.status, .failed, "crash after claim records failed/unknown diagnostic")
    assertContains(
        ambiguousRun?.notification?.detail ?? "",
        "unknown",
        "ambiguous crash between claim and ack notes unknown delivery status without retrying"
    )

    // 9. Process launch failure & timeout
    await launcher.setBehavior(.launchFailure("Launch Services error"))
    due = due.addingTimeInterval(86_400)
    await scheduler.tick(at: due)
    assertEqual(
        try await scheduler.snapshot().history.first?.notification?.status,
        .failed,
        "process launch failure records failed notification"
    )

    await launcher.setBehavior(.timeout)
    due = due.addingTimeInterval(86_400)
    await scheduler.tick(at: due)
    assertEqual(
        try await scheduler.snapshot().history.first?.notification?.status,
        .failed,
        "launcher timeout records failed notification"
    )

    // 10. Wrong recipient cannot claim another user's run
    await launcher.setBehavior(.wrongRecipientClaim(502))
    due = due.addingTimeInterval(86_400)
    await scheduler.tick(at: due)
    assertEqual(
        try await scheduler.snapshot().history.first?.notification?.status,
        .failed,
        "recipient mismatch rejected when claiming run"
    )

    // 11. Invalid run ID and expired claim rejected
    do {
        _ = try await scheduler.claimNotification(
            NotificationClaimRequest(runID: "nonexistent-run", claimToken: "tok"),
            caller: user501
        )
        fail("invalid run ID must be rejected")
    } catch {
        pass("invalid run ID rejected")
    }

    // 12. Maintenance / uninstall clears registration and cancels in-flight notifier
    await scheduler.disableNotificationsForMaintenance()
    assertFalse(
        try await scheduler.snapshot().notifications.enabled,
        "maintenance/uninstall disables notification registration"
    )
    assertTrue(await launcher.cancelledCount >= 1, "maintenance cancels in-flight notifier processes")
}

private func testOverlappingEventsAndStorageIsolation() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SchedulerStore(directory: directory, owner: getuid())
    let backups = SimulatedBackupOps()
    let launcher = SimulatedNotificationLauncher()
    let scheduler = TrimScheduler(store: store, operations: backups, notifier: launcher)
    await launcher.attach(scheduler: scheduler)
    await scheduler.load()

    let start = ISO8601DateFormatter().date(from: "2027-02-01T08:00:00Z") ?? Date()
    try await scheduler.configure(notifySchedule(), at: start)
    let user501 = XPCCallerIdentity(uid: 501, gid: 20, pid: 42)
    try await scheduler.configureNotifications(
        NotificationRegistrationPayload(
            enabled: true,
            parentAppPath: "/Applications/TimeSweep.app"
        ),
        caller: user501
    )

    // Verify notification delivery does not hold scheduler busy lock
    await launcher.setBehavior(.claimAndSubmit)
    await launcher.setLaunchDelay(120)
    let due = ISO8601DateFormatter().date(from: "2027-02-01T09:00:00Z") ?? Date()
    let tickTask = Task { await scheduler.tick(at: due) }
    try? await Task.sleep(for: .milliseconds(30))
    assertFalse(
        try await scheduler.snapshot().isBusy,
        "scheduler isBusy lock is released before notification delivery finishes"
    )
    let manualResult = await scheduler.deleteManually([["id": "manual-1"]])
    assertEqual(manualResult["manual-1"], "", "manual trim is not blocked while notification is in flight")
    await tickTask.value

    // Verify corrupt notifications.json does not pause healthy scheduling
    try Data("corrupt-json".utf8).write(to: directory.appendingPathComponent("notifications.json"))
    let reloaded = TrimScheduler(store: store, operations: backups, notifier: launcher)
    await reloaded.load(at: due)
    let snapshotAfterCorruptNotify = try await reloaded.snapshot()
    assertNotNil(
        snapshotAfterCorruptNotify.notificationError,
        "corrupt notification storage surfaces separate diagnostic"
    )
    await reloaded.tick(at: due.addingTimeInterval(86_400))
    assertEqual(
        try await reloaded.snapshot().history.count,
        2,
        "corrupt notification storage never pauses scheduled trimming"
    )
}

private func testNotificationXPCEndpoints() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SchedulerStore(directory: directory, owner: getuid())
    let backups = SimulatedBackupOps()
    let launcher = SimulatedNotificationLauncher()
    let scheduler = TrimScheduler(store: store, operations: backups, notifier: launcher)
    await launcher.attach(scheduler: scheduler)
    let listener = NSXPCListener.anonymous()
    let daemon = HelperDaemon(
        listener: listener,
        scheduler: scheduler,
        callerProvider: { XPCCallerIdentity(uid: 501, gid: 20, pid: 100) }
    )
    listener.resume()
    let connection = NSXPCConnection(listenerEndpoint: listener.endpoint)
    connection.remoteObjectInterface = NSXPCInterface(with: HelperProtocol.self)
    connection.resume()
    defer {
        connection.invalidate()
        listener.invalidate()
        withExtendedLifetime(daemon) {}
    }

    func request(_ dictionary: [String: String]) async -> [String: String] {
        await withCheckedContinuation { continuation in
            let flag = ResumptionFlag()
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                if flag.tryResume() { continuation.resume(returning: ["error": error.localizedDescription]) }
            } as! HelperProtocol
            proxy.scheduleRequest(dictionary) { reply in
                if flag.tryResume() { continuation.resume(returning: reply) }
            }
            Task {
                try? await Task.sleep(for: .seconds(5))
                if flag.tryResume() { continuation.resume(returning: ["error": "XPC timed out"]) }
            }
        }
    }

    let regPayload = try ScheduleWire.encode(
        NotificationRegistrationPayload(enabled: true, parentAppPath: "/Applications/TimeSweep.app")
    )
    let deniedConfigure = await request(["action": "configureNotifications", "payload": regPayload])
    assertContains(
        deniedConfigure["error"] ?? "",
        "authorization",
        "XPC configureNotifications requires admin authorization"
    )
    let deniedDisable = await request(["action": "disableNotifications"])
    assertContains(
        deniedDisable["error"] ?? "",
        "authorization",
        "XPC disableNotifications requires admin authorization"
    )
    let badClaim = await request([
        "action": "claimNotification",
        "payload": try ScheduleWire.encode(NotificationClaimRequest(runID: "bad", claimToken: "tok"))
    ])
    assertNotNil(badClaim["error"], "XPC claimNotification rejects disabled/unknown claim without admin prompt")
}

@MainActor
private func testMenuRemovalPolicy() {
    let mainMenu = NSMenu(title: "MainMenu")

    let appItem = NSMenuItem(title: "TimeSweep", action: nil, keyEquivalent: "")
    appItem.submenu = NSMenu(title: "TimeSweep")
    mainMenu.addItem(appItem)

    let fileItem = NSMenuItem(title: "File", action: nil, keyEquivalent: "")
    let fileMenu = NSMenu(title: "File")
    fileMenu.addItem(withTitle: "Scan Backups", action: NSSelectorFromString("scanBackups:"), keyEquivalent: "r")
    fileMenu.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
    fileItem.submenu = fileMenu
    mainMenu.addItem(fileItem)

    let editItem = NSMenuItem(title: "Edit", action: nil, keyEquivalent: "")
    let editMenu = NSMenu(title: "Edit")
    editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editItem.submenu = editMenu
    mainMenu.addItem(editItem)

    let viewItem = NSMenuItem(title: "View", action: nil, keyEquivalent: "")
    let viewMenu = NSMenu(title: "View")
    viewMenu.addItem(
        withTitle: "Enter Full Screen",
        action: #selector(NSWindow.toggleFullScreen(_:)),
        keyEquivalent: "f"
    )
    viewItem.submenu = viewMenu
    mainMenu.addItem(viewItem)

    let actionsItem = NSMenuItem(title: "Actions", action: nil, keyEquivalent: "")
    actionsItem.submenu = NSMenu(title: "Actions")
    mainMenu.addItem(actionsItem)

    let windowItem = NSMenuItem(title: "Window", action: nil, keyEquivalent: "")
    let windowMenu = NSMenu(title: "Window")
    windowMenu.addItem(
        withTitle: "Minimize",
        action: #selector(NSWindow.performMiniaturize(_:)),
        keyEquivalent: "m"
    )
    windowItem.submenu = windowMenu
    mainMenu.addItem(windowItem)

    let helpItem = NSMenuItem(title: "Help", action: nil, keyEquivalent: "")
    let helpMenu = NSMenu(title: "Help")
    helpMenu.addItem(withTitle: "License", action: NSSelectorFromString("showLicense:"), keyEquivalent: "")
    helpItem.submenu = helpMenu
    mainMenu.addItem(helpItem)

    assertEqual(mainMenu.items.count, 7, "menu starts with 7 top-level menus")
    let originalItems = mainMenu.items
    MainMenuPolicy.apply(to: mainMenu, windowsMenu: windowMenu)
    MainMenuPolicy.apply(to: mainMenu, windowsMenu: windowMenu)
    assertEqual(mainMenu.items.count, 7, "menu policy preserves SwiftUI item indices")
    assertTrue(zip(originalItems, mainMenu.items).allSatisfy { $0 === $1 }, "menu item identity and order preserved")
    let remainingTitles = mainMenu.items.filter { !$0.isHidden }.map(\.title)
    assertEqual(
        remainingTitles,
        ["TimeSweep", "File", "Actions", "Window", "Help"],
        "Edit and View menus are hidden while preserving App, File, Actions, Window, and Help"
    )
    let nextItem = NSMenuItem(title: "Additional", action: nil, keyEquivalent: "")
    mainMenu.insertItem(nextItem, at: originalItems.count)
    assertTrue(
        mainMenu.item(at: originalItems.count) === nextItem,
        "SwiftUI can continue inserting at its original next index"
    )
}

@MainActor
private func testBundledNotificationSoundIsValid() {
    let projectRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
    let soundURL = projectRoot.appendingPathComponent(
        "build/TimeSweep.app/Contents/Helpers/TimeSweep Notifications.app/"
            + "Contents/Resources/TimeSweep-Notification.aiff"
    )
    guard FileManager.default.fileExists(atPath: soundURL.path) else {
        fail("bundled notification sound is missing; build TimeSweep.app before running tests")
        return
    }
    pass("TimeSweep-Notification.aiff is bundled in the notification app")
    guard let sound = NSSound(contentsOf: soundURL, byReference: false) else {
        fail("bundled TimeSweep-Notification.aiff loads into NSSound")
        return
    }
    pass("bundled TimeSweep-Notification.aiff loads into NSSound")
    assertTrue(
        sound.duration > 0 && sound.duration < 30,
        "bundled TimeSweep-Notification.aiff duration is between 0 and 30 seconds"
    )
}

private func testParentAppURLResolution() {
    let parent = URL(fileURLWithPath: "/Applications/TimeSweep.app")
    for suffix in ["", "/"] {
        let notifier = URL(fileURLWithPath:
            "/Applications/TimeSweep.app/Contents/Helpers/TimeSweep Notifications.app" + suffix)
        assertEqual(NotificationConfiguration.parentAppURL(fromNotifierBundle: notifier), parent,
                    "notification click resolves its parent app with trailing slash: \(!suffix.isEmpty)")
    }
    for path in [
        "/Applications/TimeSweep.app/Contents/Helpers/Other.app",
        "/Applications/TimeSweep.app/Contents/TimeSweep Notifications.app",
        "/Applications/TimeSweep.app/Helpers/TimeSweep Notifications.app",
        "/Applications/TimeSweep/Contents/Helpers/TimeSweep Notifications.app"
    ] {
        assertNil(NotificationConfiguration.parentAppURL(fromNotifierBundle: URL(fileURLWithPath: path)),
                  "notification click rejects malformed parent structure: \(path)")
    }
    assertTrue(ScheduleWire.needsHelperUpdate(installedVersion: "2.2"), "legacy helper 2.2 offers update to 2.3")
    assertTrue(ScheduleWire.needsHelperUpdate(installedVersion: "2.3"), "helper 2.3 offers the app association update")
    assertFalse(ScheduleWire.needsHelperUpdate(installedVersion: "2.3.1"), "helper 2.3.1 hides update after installation")
}

func runNotificationTests() async {
    print("\n## Scheduled-Run Notifications & Menu Cleanup")
    testPayloadConstructionForTerminalOutcomes()
    testPersistentLocationAndVersionValidation()
    testParentAppURLResolution()
    await testBundledNotificationSoundIsValid()
    do {
        try testLegacyPersistenceAndRestartRecovery()
        try await testDeliveryLifecycleAndFailureModes()
        try await testOverlappingEventsAndStorageIsolation()
        try await testNotificationXPCEndpoints()
        await testMenuRemovalPolicy()
    } catch {
        fail("notification tests", details: error.localizedDescription)
    }
}
