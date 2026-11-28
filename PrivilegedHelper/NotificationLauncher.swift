import Darwin
import Foundation
import Security

struct XPCCallerIdentity: Equatable, Sendable {
    let uid: UInt32
    let gid: UInt32
    let pid: Int32
}

enum NotificationSessionState: Equatable, Sendable {
    case activeGUI
    case inactive(String)
}

protocol NotificationLaunching: Sendable {
    func validateRegistration(caller: XPCCallerIdentity, parentAppPath: String) async throws -> String
    func validateInstalledBundle(parentAppPath: String) async throws
    func sessionState(for recipientUID: UInt32) async -> NotificationSessionState
    func launchDelivery(
        runID: String,
        claimToken: String,
        configuration: NotificationConfiguration
    ) async throws
    func cancelAll() async
}

actor NotificationLauncher: NotificationLaunching {
    private var activeProcesses: [UUID: Process] = [:]
    private var isDelivering = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func validateRegistration(caller: XPCCallerIdentity, parentAppPath: String) async throws -> String {
        guard caller.uid > 0 else {
            throw ScheduleError.message("Notifications must be registered by a logged-in user account.")
        }
        let standardized = try Self.standardizedBundlePath(parentAppPath)
        guard NotificationConfiguration.isPersistentAppLocation(standardized) else {
            throw ScheduleError.message(
                "Install TimeSweep in Applications before enabling background notifications."
            )
        }
        if caller.pid > 0 {
            let callerPath = try Self.executablePath(forPID: caller.pid)
            let expectedPrefix = standardized + "/Contents/MacOS/"
            guard callerPath.hasPrefix(expectedPrefix) else {
                throw ScheduleError.message("Calling process does not match the registered application bundle.")
            }
        }
        try await validateInstalledBundle(parentAppPath: standardized)
        return standardized
    }

    func validateInstalledBundle(parentAppPath: String) async throws {
        let standardized = try Self.standardizedBundlePath(parentAppPath)
        guard NotificationConfiguration.isPersistentAppLocation(standardized) else {
            throw ScheduleError.message("Registered application path is not a persistent installed location.")
        }
        try Self.verifySignedBundle(
            atPath: standardized,
            expectedIdentifier: NotificationConfiguration.mainBundleIdentifier
        )
        let config = NotificationConfiguration(parentAppPath: standardized)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: config.nestedExecutablePath, isDirectory: &isDirectory),
              !isDirectory.boolValue else {
            throw ScheduleError.message("Bundled notification helper is missing from the application.")
        }
        try Self.verifySignedBundle(
            atPath: config.nestedAppPath,
            expectedIdentifier: NotificationConfiguration.notifierBundleIdentifier
        )
    }

    func sessionState(for recipientUID: UInt32) async -> NotificationSessionState {
        guard recipientUID > 0 else {
            return .inactive("Notification recipient is invalid.")
        }
        var consoleStat = stat()
        guard stat("/dev/console", &consoleStat) == 0 else {
            return .inactive("No active console session is available.")
        }
        guard consoleStat.st_uid == recipientUID else {
            return .inactive("Configured recipient is not the active console user.")
        }
        let domainCheck = await Self.runShortCommand("/bin/launchctl", ["print", "gui/\(recipientUID)"])
        guard domainCheck else {
            return .inactive("Configured recipient does not have an active GUI session.")
        }
        return .activeGUI
    }

    func launchDelivery(
        runID: String,
        claimToken: String,
        configuration: NotificationConfiguration
    ) async throws {
        guard UUID(uuidString: runID) != nil,
              !claimToken.isEmpty,
              let uid = configuration.recipientUID,
              let gid = configuration.recipientGID,
              uid > 0 else {
            throw ScheduleError.message("Invalid notification delivery parameters.")
        }

        await acquireDeliverySlot()
        defer { releaseDeliverySlot() }

        let arguments: [String]
        if geteuid() == 0 {
            arguments = [
                "asuser", "\(uid)",
                "/usr/sbin/chroot", "-u", "\(uid)", "-g", "\(gid)", "/",
                "/usr/bin/open", "-W", "-n", "-g", "-j",
                "-a", configuration.nestedAppPath,
                "--args", "--deliver", runID, "--token", claimToken
            ]
        } else if geteuid() == uid {
            arguments = [
                "asuser", "\(uid)",
                "/usr/bin/open", "-W", "-n", "-g", "-j",
                "-a", configuration.nestedAppPath,
                "--args", "--deliver", runID, "--token", claimToken
            ]
        } else {
            throw ScheduleError.message("Helper lacks permission to switch to the recipient user session.")
        }

        try await runBoundedProcess(executable: "/bin/launchctl", arguments: arguments, timeoutSeconds: 20)
    }

    func cancelAll() async {
        for process in activeProcesses.values where process.isRunning {
            kill(process.processIdentifier, SIGTERM)
        }
        activeProcesses.removeAll()
    }

    private func acquireDeliverySlot() async {
        if !isDelivering {
            isDelivering = true
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseDeliverySlot() {
        if waiters.isEmpty {
            isDelivering = false
        } else {
            let next = waiters.removeFirst()
            next.resume()
        }
    }

    private func runBoundedProcess(executable: String, arguments: [String], timeoutSeconds: Int) async throws {
        let id = UUID()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        activeProcesses[id] = process
        defer { activeProcesses.removeValue(forKey: id) }

        let deadline = ContinuousClock.now.advanced(by: .seconds(timeoutSeconds))
        while process.isRunning {
            if Task.isCancelled || ContinuousClock.now >= deadline {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
                throw ScheduleError.message("Notification helper launch timed out.")
            }
            try? await Task.sleep(for: .milliseconds(50))
        }

        guard process.terminationStatus == 0 else {
            throw ScheduleError.message(
                "Notification helper launch exited with status \(process.terminationStatus)."
            )
        }
    }

    private static func runShortCommand(_ executable: String, _ arguments: [String]) async -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
        } catch {
            return false
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while process.isRunning {
            if ContinuousClock.now >= deadline {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
                return false
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return process.terminationStatus == 0
    }

    private static func standardizedBundlePath(_ path: String) throws -> String {
        guard !path.isEmpty else {
            throw ScheduleError.message("Application bundle path is empty.")
        }
        let url = URL(fileURLWithPath: path).standardizedFileURL
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        guard attributes?[.type] as? FileAttributeType == .typeDirectory else {
            throw ScheduleError.message("Application bundle was not found at \(url.path).")
        }
        return url.path
    }

    private static func executablePath(forPID pid: Int32) throws -> String {
        var buffer = [CChar](repeating: 0, count: Int( MAXPATHLEN ) * 4)
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        guard length > 0 else {
            throw ScheduleError.message("Could not verify the calling application path.")
        }
        let path = String(cString: buffer)
        return URL(fileURLWithPath: path).standardizedFileURL.path
    }

    private static func verifySignedBundle(atPath path: String, expectedIdentifier: String) throws {
        var staticCode: SecStaticCode?
        let url = URL(fileURLWithPath: path) as CFURL
        guard SecStaticCodeCreateWithPath(url, [], &staticCode) == errSecSuccess,
              let staticCode else {
            throw ScheduleError.message("Could not read code signature for \(path).")
        }
        guard SecStaticCodeCheckValidity(staticCode, SecCSFlags(rawValue: 0), nil) == errSecSuccess else {
            throw ScheduleError.message("Code signature verification failed for \(path).")
        }
        var infoCF: CFDictionary?
        guard SecCodeCopySigningInformation(
            staticCode,
            SecCSFlags(rawValue: kSecCSSigningInformation),
            &infoCF
        ) == errSecSuccess,
              let info = infoCF as? [String: Any],
              let identifier = info[kSecCodeInfoIdentifier as String] as? String,
              identifier == expectedIdentifier else {
            throw ScheduleError.message("Bundle identifier mismatch for \(path).")
        }
    }
}
