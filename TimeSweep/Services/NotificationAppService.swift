import Foundation

actor NotificationAppService {
    static let shared = NotificationAppService()

    nonisolated var parentAppPath: String {
        URL(fileURLWithPath: Bundle.main.bundlePath).standardizedFileURL.path
    }

    nonisolated var isPersistentInstallLocation: Bool {
        NotificationConfiguration.isPersistentAppLocation(parentAppPath)
    }

    nonisolated var nestedAppPath: String {
        NotificationConfiguration(parentAppPath: parentAppPath).nestedAppPath
    }

    nonisolated var hasBundledNotifier: Bool {
        let executablePath = NotificationConfiguration(parentAppPath: parentAppPath).nestedExecutablePath
        return FileManager.default.isExecutableFile(atPath: executablePath)
    }

    func checkPermission() async -> NotificationPermissionReport {
        await runNotifier(mode: "--check-permission", timeoutSeconds: 15)
    }

    func requestPermission() async -> NotificationPermissionReport {
        await runNotifier(mode: "--request-permission", timeoutSeconds: 125)
    }

    func sendTestNotification() async -> NotificationPermissionReport {
        await runNotifier(mode: "--send-test", timeoutSeconds: 20)
    }

    private func runNotifier(mode: String, timeoutSeconds: Int) async -> NotificationPermissionReport {
        guard hasBundledNotifier else {
            return NotificationPermissionReport(
                status: .error,
                detail: "Bundled notification helper was not found inside the application."
            )
        }

        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("timesweep-notify-\(UUID().uuidString)")
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: false,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            return NotificationPermissionReport(status: .error, detail: error.localizedDescription)
        }
        defer { try? FileManager.default.removeItem(at: directory) }

        let reportURL = directory.appendingPathComponent("report.json")
        FileManager.default.createFile(
            atPath: reportURL.path,
            contents: Data(),
            attributes: [.posixPermissions: 0o600]
        )

        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [
            "-W", "-n", "-g", "-j",
            "-a", nestedAppPath,
            "--args", mode, "--report-file", reportURL.path
        ]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice

        do {
            try process.run()
        } catch {
            return NotificationPermissionReport(status: .error, detail: error.localizedDescription)
        }

        let deadline = ContinuousClock.now.advanced(by: .seconds(timeoutSeconds))
        while process.isRunning {
            if Task.isCancelled || ContinuousClock.now >= deadline {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
                return NotificationPermissionReport(
                    status: .error,
                    detail: "Notification helper timed out."
                )
            }
            try? await Task.sleep(for: .milliseconds(50))
        }

        guard let data = try? Data(contentsOf: reportURL),
              !data.isEmpty,
              let text = String(data: data, encoding: .utf8),
              let report = try? ScheduleWire.decode(NotificationPermissionReport.self, from: text) else {
            return NotificationPermissionReport(
                status: .error,
                detail: "Notification helper did not return a status report."
            )
        }
        return report
    }
}
