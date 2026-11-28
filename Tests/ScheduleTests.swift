import Foundation

private let destinationID = "AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA"
private let volumeUUID = "BBBBBBBB-BBBB-BBBB-BBBB-BBBBBBBBBBBB"
private let testDestination = ScheduledDestination(
    id: destinationID, name: "Test Backup", volumeUUID: volumeUUID, mountPoint: "/Volumes/SchedulerTestDrive"
)

private func date(_ text: String) -> Date { ISO8601DateFormatter().date(from: text)! }

private func schedule() -> TrimSchedule {
    var value = TrimSchedule()
    value.enabled = true
    value.destinationID = destinationID
    value.volumeUUID = volumeUUID
    value.destinationName = "Test Backup"
    value.timeZoneIdentifier = "UTC"
    return value
}

private actor FakeBackups: ScheduledBackupOperating {
    var runs = 0
    var delay = false
    var outcome = ScheduledOutcome(outcome: "Completed", detail: "2 deleted", deleted: 2)
    func setDelay() { delay = true }
    func setRetry() { outcome = ScheduledOutcome(outcome: "Skipped", detail: "Offline", retry: true) }
    func destinations() async throws -> [ScheduledDestination] { [testDestination] }
    func trim(_ schedule: TrimSchedule, at date: Date) async -> ScheduledOutcome {
        runs += 1
        if delay { try? await Task.sleep(for: .milliseconds(200)) }
        return outcome
    }
    func deleteManually(_ backups: [[String: String]]) async -> [String: String] { ["manual": ""] }
}

private actor FakeCommands: HelperCommandRunning {
    var deletes: [[String]] = []
    var wrongVolume = false
    var busy = false
    var badStatus = false
    var failDeletion = false
    func setWrongVolume() { wrongVolume = true }
    func setBusy() { busy = true }
    func setBadStatus() { badStatus = true }
    func setFailDeletion() { failDeletion = true }
    private func plist(_ value: Any) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
    }
    func run(_ executable: String, _ args: [String]) async throws -> Data {
        if args == ["destinationinfo", "-X"] {
            return try plist(["Destinations": [["ID": destinationID, "Name": "Test Backup",
                                                "MountPoint": testDestination.mountPoint]]])
        }
        if args == ["status"] {
            return Data((badStatus ? "Unknown output" : "Backup session status:\n{ Running = \(busy ? 1 : 0); }").utf8)
        }
        if args.first == "info" {
            return try plist(["FilesystemType": "apfs", "MountPoint": testDestination.mountPoint,
                              "WritableVolume": true, "APFSSnapshot": false,
                              "VolumeUUID": wrongVolume ? destinationID : volumeUUID] as [String: Any])
        }
        if args.contains("listSnapshots") {
            return try plist(["Snapshots": [
                ["SnapshotName": "com.apple.TimeMachine.2020-01-01-090000.backup", "SnapshotUUID": destinationID],
                ["SnapshotName": "com.apple.TimeMachine.2021-01-01-090000.backup", "SnapshotUUID": volumeUUID],
                ["SnapshotName": "com.apple.os.update-2020-01-01-090000", "SnapshotUUID": UUID().uuidString]
            ]])
        }
        if args.contains("deleteSnapshot") {
            deletes.append(args)
            if failDeletion { throw ScheduleError.message("Simulated disk failure") }
            return Data()
        }
        throw ScheduleError.message("Unexpected command: \(executable) \(args)")
    }
}

private func testCalendarSchedule() {
    var value = schedule()
    assertEqual(value.nextRun(after: date("2026-10-08T08:00:00Z")), date("2026-10-08T09:00:00Z"), "daily clock time")
    assertEqual(value.nextRun(after: date("2026-10-08T09:00:00Z")), date("2026-10-09T09:00:00Z"), "no duplicate same-time run")
    value.frequency = .weekly
    assertEqual(value.nextRun(after: date("2026-10-08T09:00:00Z")), date("2026-10-11T09:00:00Z"), "weekly Sunday")
    value.enabled = false
    assertNil(value.nextRun(after: Date()), "disabled schedule has no next run")
    value = schedule()
    value.hour = 99
    assertNil(value.nextRun(after: Date()), "invalid hour rejected")
    value = schedule()
    value.retentionValue = -1
    assertNil(value.nextRun(after: Date()), "negative retention rejected")
    value = schedule()
    value.volumeUUID = "not a UUID"
    assertNil(value.nextRun(after: Date()), "invalid volume identity rejected")
    value = schedule()
    value.hour = 2
    value.minute = 30
    value.timeZoneIdentifier = "America/Chicago"
    assertEqual(value.nextRun(after: date("2026-03-08T06:00:00Z")), date("2026-03-08T08:00:00Z"), "DST gap moves to next valid time")
    value.hour = 1
    assertEqual(value.nextRun(after: date("2026-11-01T05:00:00Z")), date("2026-11-01T06:30:00Z"), "DST repeated time chooses first occurrence")
    assertEqual(value.nextRun(after: date("2026-11-01T06:30:00Z")), date("2026-11-02T07:30:00Z"), "DST fall-back does not run twice")
}

private func testSchedulerPersistence() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SchedulerStore(directory: directory, owner: getuid())
    let fake = FakeBackups()
    let scheduler = TrimScheduler(store: store, operations: fake)
    await scheduler.load()
    let start = date("2027-10-08T08:00:00Z")
    try await scheduler.configure(schedule(), at: start)
    let reloaded = TrimScheduler(store: store, operations: fake)
    await reloaded.load(at: start)
    assertEqual(try await reloaded.snapshot().nextRun, date("2027-10-08T09:00:00Z"), "schedule survives helper restart")
    let overdue = date("2027-10-12T10:00:00Z")
    await reloaded.tick(at: overdue)
    await reloaded.tick(at: overdue)
    assertEqual(await fake.runs, 1, "missed days coalesce into one catch-up run")
    var saved = try store.load()
    assertEqual(saved.history.first?.deleted, 2, "completed result persists without app")
    assertEqual(saved.nextRun, date("2027-10-13T09:00:00Z"), "next run advances after catch-up")
    saved.history.insert(ScheduledRun(startedAt: overdue, destinationName: "Test", trigger: "Scheduled"), at: 0)
    try store.save(saved)
    let recovered = TrimScheduler(store: store, operations: fake)
    await recovered.load(at: overdue)
    assertEqual(try await recovered.snapshot().history.first?.outcome, "Interrupted", "unfinished run marked interrupted")
    let priorNext = try await recovered.snapshot().nextRun
    try await recovered.clearHistory()
    assertEqual(try await recovered.snapshot().history.count, 0, "history clears")
    assertEqual(try await recovered.snapshot().nextRun, priorNext, "clearing history preserves schedule")
    var disabled = schedule()
    disabled.enabled = false
    try await recovered.configure(disabled, at: overdue)
    await recovered.tick(at: overdue.addingTimeInterval(100_000))
    assertEqual(await fake.runs, 1, "disabled schedule never trims")
    let attrs = try FileManager.default.attributesOfItem(atPath: directory.appendingPathComponent("schedule.json").path)
    assertEqual((attrs[.posixPermissions] as? NSNumber)?.intValue, 0o600, "state file is private")
}

private func testSchedulerExclusionAndRetry() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let fake = FakeBackups()
    await fake.setDelay()
    await fake.setRetry()
    let scheduler = TrimScheduler(store: SchedulerStore(directory: directory, owner: getuid()), operations: fake)
    await scheduler.load()
    try await scheduler.configure(schedule(), at: date("2027-10-08T08:00:00Z"))
    let due = date("2027-10-08T09:00:00Z")
    let task = Task { await scheduler.tick(at: due) }
    for _ in 0..<100 {
        if try await scheduler.snapshot().isBusy { break }
        try? await Task.sleep(for: .milliseconds(1))
    }
    let result = await scheduler.deleteManually([["id": "manual"]])
    assertContains(result["manual"] ?? "", "already running", "manual trim cannot overlap scheduled trim")
    do {
        try await scheduler.configure(schedule())
        fail("schedule changes blocked while trimming")
    } catch { pass("schedule changes blocked while trimming") }
    await scheduler.tick(at: due)
    await task.value
    assertEqual(await fake.runs, 1, "concurrent scheduler ticks do not duplicate work")
    assertEqual(try await scheduler.snapshot().nextRun, due.addingTimeInterval(3_600), "offline destination retries in one hour")
    assertEqual(try await scheduler.snapshot().history.first?.outcome, "Skipped", "skipped run is visible in history")
}

private func testBackupSelection() async {
    let fake = FakeCommands()
    let ops = ScheduledBackupOperations(command: fake)
    let result = await ops.trim(schedule(), at: date("2026-10-08T09:00:00Z"))
    assertEqual(result.deleted, 1, "only old Time Machine snapshots are deleted; newest is preserved")
    let deletes = await fake.deletes
    assertEqual(deletes.first, ["apfs", "deleteSnapshot", volumeUUID, "-uuid", destinationID], "deletion targets verified volume and snapshot UUIDs")
    await fake.setWrongVolume()
    let wrong = await ops.trim(schedule(), at: Date())
    assertTrue(wrong.retry, "changed volume identity is skipped")
    assertEqual(await fake.deletes.count, 1, "wrong drive cannot be deleted")
    let busy = FakeCommands()
    await busy.setBusy()
    let busyResult = await ScheduledBackupOperations(command: busy).trim(schedule(), at: Date())
    assertTrue(busyResult.retry, "active Time Machine backup causes retry")
    assertEqual(await busy.deletes.count, 0, "no deletion during active backup")
    let bad = FakeCommands()
    await bad.setBadStatus()
    let badResult = await ScheduledBackupOperations(command: bad).trim(schedule(), at: Date())
    assertEqual(badResult.outcome, "Failed", "unreadable backup status fails closed")
    assertEqual(await bad.deletes.count, 0, "unknown status prevents deletion")
    let failure = FakeCommands()
    await failure.setFailDeletion()
    let failed = await ScheduledBackupOperations(command: failure).trim(schedule(), at: Date())
    assertEqual(failed.failed, 1, "failed deletions counted")
    assertEqual(failed.deleted, 0, "failed deletions never counted as success")
    assertContains(failed.detail, "Simulated disk failure", "history records deletion failure details")
    assertNil(ScheduledSnapshot.parse(["SnapshotName": "com.apple.TimeMachine.2026-02-30-090000.backup", "SnapshotUUID": volumeUUID]), "invalid date rejected")
    assertFalse(ScheduleAuthorization.validate("invalid"), "malformed authorization rejected")
    assertFalse(ScheduleAuthorization.validate(Data(repeating: 0, count: 32).base64EncodedString()), "forged authorization rejected")
}

private func testCorruptStore() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SchedulerStore(directory: directory, owner: getuid())
    try store.save(SchedulerState())
    try Data("invalid JSON".utf8).write(to: directory.appendingPathComponent("schedule.json"))
    let fake = FakeBackups()
    let scheduler = TrimScheduler(store: store, operations: fake)
    await scheduler.load()
    await scheduler.tick(at: Date())
    do { _ = try await scheduler.snapshot(); fail("corrupt state reports failure") }
    catch { pass("corrupt state reports failure") }
    assertEqual(await fake.runs, 0, "corrupt configuration cannot trigger deletion")
    try await scheduler.configure(schedule(), at: date("2027-10-08T08:00:00Z"))
    try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: directory.path)
    await scheduler.tick(at: date("2027-10-08T09:00:00Z"))
    assertEqual(await fake.runs, 0, "failure to persist run intent prevents deletion")
    do { try store.save(SchedulerState()); fail("unsafe storage permissions rejected") }
    catch { pass("unsafe storage permissions rejected") }
}

func runScheduleTests() async {
    print("\n## Background Scheduler (production sources, simulated commands)")
    testCalendarSchedule()
    do {
        try await testMonthlySchedule()
        try testScheduleMigrationAndVersions()
        try await testSchedulerPersistence()
        try await testSchedulerExclusionAndRetry()
        await testBackupSelection()
        try await testCorruptStore()
        try await testScheduleXPC()
        let output = try await HelperCommand().run("/usr/bin/printf", ["literal output"])
        assertEqual(String(data: output, encoding: .utf8), "literal output", "helper command runner captures output")
        let largeOutput = try await HelperCommand().run("/usr/bin/head", ["-c", "200000", "/dev/zero"])
        assertEqual(largeOutput.count, 200_000, "large command output cannot deadlock a pipe")
        do { _ = try await HelperCommand().run("/usr/bin/false", []); fail("silent command failure rejected") }
        catch { assertFalse(error.localizedDescription.isEmpty, "silent command failure never looks like success") }
    } catch { fail("schedule tests", details: error.localizedDescription) }
}

private func testScheduleXPC() async throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let scheduler = TrimScheduler(store: SchedulerStore(directory: directory, owner: getuid()), operations: FakeBackups())
    let listener = NSXPCListener.anonymous()
    let daemon = HelperDaemon(listener: listener, scheduler: scheduler)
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
    let response = await request(["action": "state"])
    let state = try ScheduleWire.decode(SchedulerState.self, from: response["payload"] ?? "")
    assertFalse(state.schedule.enabled, "new XPC API returns disabled default schedule")
    let destinations = await request(["action": "destinations"])
    let choices = try ScheduleWire.decode([ScheduledDestination].self, from: destinations["payload"] ?? "")
    assertEqual(choices.first?.volumeUUID, volumeUUID, "destination list survives XPC serialization")
    for action in ["save", "run", "clear"] {
        let denied = await request(["action": action, "payload": try ScheduleWire.encode(schedule())])
        assertContains(denied["error"] ?? "", "authorization", "XPC \(action) requires authorization")
    }
    let unknown = await request(["action": "unknown"])
    assertContains(unknown["error"] ?? "", "Unknown", "unknown XPC action rejected")
    assertFalse(try await scheduler.snapshot().schedule.enabled, "unauthorized requests cannot enable schedule")
}

private func testMonthlySchedule() async throws {
    var value = schedule()
    value.frequency = .monthly
    value.dayOfMonth = 31
    let examples: [(String, String, String)] = [
        ("2027-01-01T00:00:00Z", "2027-01-31T09:00:00Z", "monthly day in current month"),
        ("2027-01-31T09:00:00Z", "2027-02-28T09:00:00Z", "short February uses last day"),
        ("2028-01-31T09:00:00Z", "2028-02-29T09:00:00Z", "leap year uses February 29"),
        ("2027-04-01T00:00:00Z", "2027-04-30T09:00:00Z", "30-day month uses last day"),
        ("2027-04-30T09:00:00Z", "2027-05-31T09:00:00Z", "monthly day does not drift after shorter month"),
        ("2027-12-31T09:00:00Z", "2028-01-31T09:00:00Z", "monthly schedule crosses year boundary")
    ]
    for (start, next, label) in examples {
        assertEqual(value.nextRun(after: date(start)), date(next), label)
    }
    let saved = try ScheduleWire.decode(TrimSchedule.self, from: ScheduleWire.encode(value))
    assertEqual(saved, value, "monthly schedule round-trips all settings")
    value.dayOfMonth = 0
    assertNil(value.nextRun(after: Date()), "monthly day zero rejected")
    value.dayOfMonth = 32
    assertNil(value.nextRun(after: Date()), "monthly day above 31 rejected")
    value.dayOfMonth = 8
    value.hour = 2
    value.minute = 30
    value.timeZoneIdentifier = "America/Chicago"
    assertEqual(value.nextRun(after: date("2026-03-01T00:00:00Z")), date("2026-03-08T08:00:00Z"), "monthly DST gap uses next valid time")
    value.dayOfMonth = 1
    value.hour = 1
    assertEqual(value.nextRun(after: date("2026-11-01T06:30:00Z")), date("2026-12-01T07:30:00Z"), "monthly fall-back does not run twice")

    let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: directory) }
    let store = SchedulerStore(directory: directory, owner: getuid())
    let fake = FakeBackups()
    let scheduler = TrimScheduler(store: store, operations: fake)
    await scheduler.load()
    try await scheduler.configure(saved, at: date("2027-01-01T00:00:00Z"))
    let restarted = TrimScheduler(store: store, operations: fake)
    await restarted.load(at: date("2027-03-05T12:00:00Z"))
    await restarted.tick(at: date("2027-03-05T12:00:00Z"))
    await restarted.tick(at: date("2027-03-05T12:00:00Z"))
    assertEqual(await fake.runs, 1, "missed monthly runs coalesce after restart")
    assertEqual(try await restarted.snapshot().nextRun, date("2027-03-31T09:00:00Z"), "monthly next run survives restart")
    assertEqual(try store.load().history.count, 1, "monthly run outcome persisted to History")
}

private func testScheduleMigrationAndVersions() throws {
    var old = schedule()
    old.frequency = .weekly
    old.weekday = 6
    old.minute = 45
    old.retentionUnit = .months
    old.retentionValue = 6
    var object = try JSONSerialization.jsonObject(with: JSONEncoder().encode(old)) as! [String: Any]
    object.removeValue(forKey: "dayOfMonth")
    let legacy = try JSONSerialization.data(withJSONObject: object)
    let migrated = try JSONDecoder().decode(TrimSchedule.self, from: legacy)
    assertEqual(migrated, old, "version 2.0 settings survive missing monthly field")
    assertEqual(migrated.dayOfMonth, 1, "legacy schedules default monthly selector to first day")
    assertTrue(ScheduleWire.needsHelperUpdate(installedVersion: "1.0"), "legacy helper offers update")
    assertTrue(ScheduleWire.needsHelperUpdate(installedVersion: "2.0"), "pre-monthly helper offers update")
    assertFalse(ScheduleWire.needsHelperUpdate(installedVersion: ScheduleWire.helperVersion), "update hidden when running helper is current")
    assertFalse(ScheduleWire.needsHelperUpdate(installedVersion: "2.10"), "newer helper does not offer downgrade")
    assertTrue(ScheduleWire.supportsScheduling("2.0"), "old scheduler can still be checked and disabled before updating")
    assertFalse(ScheduleWire.supportsScheduling("1.0"), "legacy helper has no scheduler API")
}
