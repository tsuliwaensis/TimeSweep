import Foundation

/// Simple wrapper to safely share a flag across contexts
private final class ResumptionFlag {
    private var resumed = false
    private let lock = NSLock()

    /// Returns true if this is the first call, false if already resumed
    func tryResume() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !resumed else { return false }
        resumed = true
        return true
    }
}

actor HelperClient {

    private var connection: NSXPCConnection?

    private let machServiceName = "com.rhpt.TimeSweepHelper"
    private let helperBinary = "/usr/local/bin/TimeSweep AutoTrim Executor"
    private let legacyHelperBinary = "/usr/local/bin/TimeSweep-helper"
    private let helperPlist = "/Library/LaunchDaemons/com.rhpt.TimeSweep.helper.plist"

    // MARK: - Installation Check

    nonisolated var isInstalled: Bool {
        (FileManager.default.fileExists(atPath: helperBinary)
            || FileManager.default.fileExists(atPath: legacyHelperBinary))
            && FileManager.default.fileExists(atPath: helperPlist)
    }

    // MARK: - Install

    func ensureInstalled() async throws {
        guard !isInstalled else { return }
        try await installOrUpdate()
    }

    func installOrUpdate() async throws {
        if isInstalled, let installedVersion = try? await version(),
           ScheduleWire.supportsScheduling(installedVersion) {
            let state = try ScheduleWire.decode(SchedulerState.self, from: await scheduleRequest("state"))
            guard !state.isBusy else {
                throw ScheduleError.message("Wait for the current trim before updating the helper.")
            }
            if ScheduleWire.supportsNotifications(installedVersion) {
                _ = try? await scheduleRequest("disableNotifications")
            }
        }

        let bundlePath = Bundle.main.bundlePath
        let srcBinary = "\(bundlePath)/Contents/Library/LaunchServices/TimeSweep AutoTrim Executor"
        let srcPlist = "\(bundlePath)/Contents/Library/LaunchServices/com.rhpt.TimeSweep.helper.plist"

        guard FileManager.default.fileExists(atPath: srcBinary), FileManager.default.fileExists(atPath: srcPlist) else {
            throw TMUtilTypes.TMError.processFailed("Helper binary not found in app bundle")
        }

        let script = """
        set -e
        mkdir -p /usr/local/bin
        if launchctl print system/com.rhpt.TimeSweep.helper >/dev/null 2>&1; then
            launchctl bootout system/com.rhpt.TimeSweep.helper
        fi
        /usr/bin/install -o root -g wheel -m 755 \(shellQuote(srcBinary)) \(shellQuote(helperBinary))
        /usr/bin/install -o root -g wheel -m 644 \(shellQuote(srcPlist)) \(shellQuote(helperPlist))
        launchctl bootstrap system \(shellQuote(helperPlist))
        rm -f \(shellQuote(legacyHelperBinary))
        """

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = [
            "-e",
            "do shell script \"\(appleScriptQuote(script))\" with administrator privileges"
        ]

        let errPipe = Pipe()
        task.standardError = errPipe

        try task.run()
        task.waitUntilExit()

        guard task.terminationStatus == 0 else {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errMsg = String(data: errData, encoding: .utf8) ?? "Unknown error"
            if errMsg.localizedCaseInsensitiveContains("cancelled")
                || errMsg.localizedCaseInsensitiveContains("(-128)") {
                throw TMUtilTypes.TMError.processFailed("Installation cancelled by user")
            }
            throw TMUtilTypes.TMError.processFailed("Helper installation failed: \(errMsg)")
        }
        connection?.invalidate()
        connection = nil

        let runningVersion = try await version()
        guard !ScheduleWire.needsHelperUpdate(installedVersion: runningVersion) else {
            throw ScheduleError.message(
                "Installed helper reported version \(runningVersion); expected \(ScheduleWire.helperVersion)."
            )
        }
    }

    private func shellQuote(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    private func appleScriptQuote(_ value: String) -> String {
        value.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
    }

    // MARK: - Uninstall

    func uninstall() async throws {
        if isInstalled, let installedVersion = try? await version(),
           ScheduleWire.supportsScheduling(installedVersion) {
            var state = try ScheduleWire.decode(SchedulerState.self, from: await scheduleRequest("state"))
            state.schedule.enabled = false
            _ = try await scheduleRequest("save", payload: ScheduleWire.encode(state.schedule))
            if ScheduleWire.supportsNotifications(installedVersion) {
                _ = try? await scheduleRequest("disableNotifications")
            }
        }
        let script = """
        set -e
        if launchctl print system/com.rhpt.TimeSweep.helper >/dev/null 2>&1; then
            launchctl bootout system/com.rhpt.TimeSweep.helper
        fi
        rm -f "\(helperBinary)" "\(legacyHelperBinary)" "\(helperPlist)"
        """

        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        task.arguments = [
            "-e",
            "do shell script \"\(script.replacingOccurrences(of: "\"", with: "\\\""))\" with administrator privileges"
        ]

        let errPipe = Pipe()
        task.standardError = errPipe

        try task.run()
        task.waitUntilExit()

        guard task.terminationStatus == 0 else {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errMsg = String(data: errData, encoding: .utf8) ?? "Unknown error"
            if errMsg.localizedCaseInsensitiveContains("cancelled")
                || errMsg.localizedCaseInsensitiveContains("(-128)") {
                throw TMUtilTypes.TMError.processFailed("Uninstallation cancelled by user")
            }
            throw TMUtilTypes.TMError.processFailed("Helper uninstallation failed: \(errMsg)")
        }
        connection?.invalidate()
        connection = nil
    }

    // MARK: - Connection

    private func connect() throws -> HelperProtocol {
        if let existing = connection {
            return existing.remoteObjectProxy as! HelperProtocol // swiftlint:disable:this force_cast
        }

        let newConnection = NSXPCConnection(machServiceName: machServiceName, options: .privileged)
        newConnection.remoteObjectInterface = NSXPCInterface(with: HelperProtocol.self)
        newConnection.interruptionHandler = { [weak self] in
            Task { [weak self] in
                await self?.handleInterruption()
            }
        }
        newConnection.invalidationHandler = { [weak self] in
            Task { [weak self] in
                await self?.handleInvalidation()
            }
        }
        newConnection.resume()
        connection = newConnection

        guard let proxy = newConnection.remoteObjectProxy as? HelperProtocol else {
            throw TMUtilTypes.TMError.processFailed("Could not create XPC proxy")
        }
        return proxy
    }

    private func handleInterruption() {
        connection = nil
    }

    private func handleInvalidation() {
        connection = nil
    }

    // MARK: - Protocol Methods

    func scheduleRequest(_ action: String, payload: String = "") async throws -> String {
        guard isInstalled else { throw ScheduleError.message("Install the helper in Settings > Helper first.") }
        let installedVersion = try await version()
        guard ScheduleWire.supportsScheduling(installedVersion) else {
            throw ScheduleError.message("Update the helper in Settings > Helper to enable background schedules.")
        }
        if action == "save", !ScheduleWire.supportsMonthlyScheduling(installedVersion),
           try ScheduleWire.decode(TrimSchedule.self, from: payload).frequency == .monthly {
            throw ScheduleError.message("Update the helper in Settings > Helper to enable monthly schedules.")
        }
        let notificationActions = [
            "configureNotifications",
            "refreshNotificationPath",
            "disableNotifications",
            "claimNotification",
            "acknowledgeNotification"
        ]
        if notificationActions.contains(action), !ScheduleWire.supportsNotifications(installedVersion) {
            throw ScheduleError.message("Update the helper in Settings > Helper to enable background notifications.")
        }
        var request = ["action": action, "payload": payload]
        var authorization: ScheduleAuthorization?
        if ["save", "run", "clear", "configureNotifications", "disableNotifications"].contains(action) {
            authorization = try ScheduleAuthorization()
            request["authorization"] = try authorization?.externalForm()
        }
        defer { withExtendedLifetime(authorization) {} }
        let proxy = try connect()
        let response: [String: String] = try await withCheckedThrowingContinuation { continuation in
            let flag = ResumptionFlag()
            proxy.scheduleRequest(request) { response in
                if flag.tryResume() { continuation.resume(returning: response) }
            }
            Task {
                try? await Task.sleep(for: .seconds(30))
                if flag.tryResume() {
                    continuation.resume(
                        throwing: ScheduleError.message("Helper request timed out. Refresh to check its state.")
                    )
                }
            }
        }
        if let error = response["error"] { throw ScheduleError.message(error) }
        guard let payload = response["payload"] else { throw ScheduleError.message("Invalid helper response.") }
        return payload
    }

    func ping() async throws -> Bool {
        let proxy = try connect()
        return try await withCheckedThrowingContinuation { continuation in
            let flag = ResumptionFlag()

            proxy.ping { alive in
                if flag.tryResume() {
                    continuation.resume(returning: alive)
                }
            }

            Task {
                try? await Task.sleep(for: .seconds(5))
                if flag.tryResume() {
                    continuation.resume(throwing: TMUtilTypes.TMError.processFailed("XPC call timed out"))
                }
            }
        }
    }

    func version() async throws -> String {
        let proxy = try connect()
        return try await withCheckedThrowingContinuation { continuation in
            let flag = ResumptionFlag()

            proxy.version { version in
                if flag.tryResume() {
                    continuation.resume(returning: version)
                }
            }

            Task {
                try? await Task.sleep(for: .seconds(5))
                if flag.tryResume() {
                    continuation.resume(throwing: TMUtilTypes.TMError.processFailed("XPC call timed out"))
                }
            }
        }
    }

    func deleteBackups(_ backups: [TimeMachineBackup]) async throws -> [String: String] {
        let proxy = try connect()

        let helperBackups: [[String: String]] = backups.compactMap { backup in
            guard let volumePath = backup.volumePath, let snapshotName = backup.snapshotName else {
                return nil
            }
            return [
                "id": backup.id,
                "path": backup.path,
                "snapshotName": snapshotName,
                "volumePath": volumePath
            ]
        }

        return try await withCheckedThrowingContinuation { continuation in
            let flag = ResumptionFlag()

            proxy.deleteBackups(helperBackups) { results in
                if flag.tryResume() {
                    continuation.resume(returning: results)
                }
            }

            Task {
                try? await Task.sleep(for: .seconds(30))
                if flag.tryResume() {
                    continuation.resume(
                        throwing: TMUtilTypes.TMError.processFailed("XPC call timed out")
                    )
                }
            }
        }
    }
}
