import AppKit
import Foundation
import UserNotifications

@MainActor
final class NotificationAppDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    private static let notificationSound = UNNotificationSound(
        named: UNNotificationSoundName("TimeSweep-Notification.aiff")
    )

    private enum LaunchMode {
        case checkPermission(reportPath: String?)
        case requestPermission(reportPath: String?)
        case sendTest(reportPath: String?)
        case deliver(runID: String, token: String)
        case responseOrOrdinary
    }

    private let client = NotificationClient()
    private var handledNotificationResponse = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        UNUserNotificationCenter.current().delegate = self
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        let mode = Self.parseArguments(Array(CommandLine.arguments.dropFirst()))
        let timeoutSeconds: Int = switch mode {
        case .requestPermission: 120
        case .deliver, .sendTest: 15
        case .checkPermission: 10
        case .responseOrOrdinary: 10
        }

        Task {
            try? await Task.sleep(for: .seconds(timeoutSeconds))
            if case .checkPermission(let path) = mode {
                Self.writeReport(
                    NotificationPermissionReport(status: .error, detail: "Permission check timed out."),
                    to: path
                )
            } else if case .requestPermission(let path) = mode {
                Self.writeReport(
                    NotificationPermissionReport(status: .error, detail: "Permission setup timed out."),
                    to: path
                )
            } else if case .sendTest(let path) = mode {
                Self.writeReport(
                    NotificationPermissionReport(status: .error, detail: "Test notification timed out."),
                    to: path
                )
            }
            NSApp.terminate(nil)
        }

        Task {
            await execute(mode)
        }
    }

    private func execute(_ mode: LaunchMode) async {
        switch mode {
        case .checkPermission(let reportPath):
            let report = await Self.currentPermissionReport()
            Self.writeReport(report, to: reportPath)
            NSApp.terminate(nil)
        case .requestPermission(let reportPath):
            let report = await Self.requestPermissionAndReport()
            Self.writeReport(report, to: reportPath)
            NSApp.terminate(nil)
        case .sendTest(let reportPath):
            let report = await Self.sendTestNotification()
            Self.writeReport(report, to: reportPath)
            NSApp.terminate(nil)
        case .deliver(let runID, let token):
            await deliverCompletedRun(runID: runID, token: token)
            NSApp.terminate(nil)
        case .responseOrOrdinary:
            try? await Task.sleep(for: .milliseconds(800))
            if !handledNotificationResponse {
                NSApp.terminate(nil)
            }
        }
    }

    private func deliverCompletedRun(runID: String, token: String) async {
        guard UUID(uuidString: runID) != nil, !token.isEmpty else { return }
        let payload: NotificationPayload
        do {
            payload = try await client.claim(runID: runID, claimToken: token)
        } catch {
            return
        }

        let settings = await UNUserNotificationCenter.current().notificationSettings()
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            let reason = settings.authorizationStatus == .denied
                ? "Notifications are disabled in System Settings."
                : "Notifications have not been authorized yet."
            try? await client.acknowledge(runID: runID, claimToken: token, submitted: false, detail: reason)
            return
        }

        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.body = payload.body
        content.sound = Self.notificationSound
        do {
            let request = UNNotificationRequest(identifier: payload.runID, content: content, trigger: nil)
            try await UNUserNotificationCenter.current().add(request)
            try? await client.acknowledge(
                runID: runID,
                claimToken: token,
                submitted: true,
                detail: "Submitted to Notification Center."
            )
        } catch {
            try? await client.acknowledge(
                runID: runID,
                claimToken: token,
                submitted: false,
                detail: error.localizedDescription
            )
        }
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let isDefaultAction = response.actionIdentifier == UNNotificationDefaultActionIdentifier
        completionHandler()
        Task { @MainActor in
            self.handledNotificationResponse = true
            guard isDefaultAction else {
                NSApp.terminate(nil)
                return
            }
            self.openMainApplication()
        }
    }

    private func openMainApplication() {
        guard let url = NotificationConfiguration.parentAppURL(fromNotifierBundle: Bundle.main.bundleURL),
              Bundle(url: url)?.bundleIdentifier == NotificationConfiguration.mainBundleIdentifier else {
            NSApp.terminate(nil)
            return
        }
        NSApp.yieldActivation(toApplicationWithBundleIdentifier: NotificationConfiguration.mainBundleIdentifier)
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: configuration) { _, _ in
            Task { @MainActor in
                NSApp.terminate(nil)
            }
        }
    }

    private static func currentPermissionReport() async -> NotificationPermissionReport {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return mapSettings(settings)
    }

    private static func requestPermissionAndReport() async -> NotificationPermissionReport {
        do {
            _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
        } catch {
            return NotificationPermissionReport(status: .error, detail: error.localizedDescription)
        }
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        return mapSettings(settings)
    }

    private static func sendTestNotification() async -> NotificationPermissionReport {
        var settings = await UNUserNotificationCenter.current().notificationSettings()
        if settings.authorizationStatus == .notDetermined {
            do {
                _ = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
                settings = await UNUserNotificationCenter.current().notificationSettings()
            } catch {
                return NotificationPermissionReport(status: .error, detail: error.localizedDescription)
            }
        }
        guard settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional else {
            return mapSettings(settings)
        }
        let content = UNMutableNotificationContent()
        content.title = "TimeSweep"
        content.body = "Background trim notifications are active for your account."
        content.sound = notificationSound
        do {
            let request = UNNotificationRequest(
                identifier: "test-\(UUID().uuidString)",
                content: content,
                trigger: nil
            )
            try await UNUserNotificationCenter.current().add(request)
            return NotificationPermissionReport(
                status: settings.authorizationStatus == .provisional ? .provisional : .authorized,
                detail: "Test notification submitted."
            )
        } catch {
            return NotificationPermissionReport(status: .error, detail: error.localizedDescription)
        }
    }

    private static func mapSettings(_ settings: UNNotificationSettings) -> NotificationPermissionReport {
        switch settings.authorizationStatus {
        case .notDetermined:
            return NotificationPermissionReport(
                status: .notDetermined,
                detail: "Permission not yet requested for TimeSweep Notifications."
            )
        case .denied:
            return NotificationPermissionReport(
                status: .denied,
                detail: "Notifications are turned off in System Settings > Notifications."
            )
        case .authorized:
            return NotificationPermissionReport(status: .authorized, detail: "Notification permission granted.")
        case .provisional:
            return NotificationPermissionReport(
                status: .provisional,
                detail: "Provisional notification permission granted."
            )
        @unknown default:
            return NotificationPermissionReport(status: .notDetermined, detail: "Unknown notification status.")
        }
    }

    private static func writeReport(_ report: NotificationPermissionReport, to path: String?) {
        guard let path, !path.isEmpty else { return }
        let tempRoot = (NSTemporaryDirectory() as NSString).standardizingPath
        let standardized = (path as NSString).standardizingPath
        let isAllowedTemp = standardized.hasPrefix(tempRoot + "/")
            || standardized.hasPrefix("/private/tmp/")
            || standardized.hasPrefix("/tmp/")
        guard isAllowedTemp,
              !standardized.components(separatedBy: "/").contains("..") else { return }
        if let attributes = try? FileManager.default.attributesOfItem(atPath: standardized),
           (attributes[.ownerAccountID] as? NSNumber)?.uint32Value != getuid() {
            return
        }
        guard let encoded = try? ScheduleWire.encode(report) else { return }
        try? Data(encoded.utf8).write(to: URL(fileURLWithPath: standardized), options: .atomic)
    }

    private static func parseArguments(_ args: [String]) -> LaunchMode {
        var runID: String?
        var token: String?
        var reportPath: String?
        var modeFlag: String?

        var index = 0
        while index < args.count {
            let arg = args[index]
            switch arg {
            case "--check-permission", "--request-permission", "--send-test":
                modeFlag = arg
            case "--deliver":
                modeFlag = "--deliver"
                if index + 1 < args.count {
                    index += 1
                    runID = args[index]
                }
            case "--token":
                if index + 1 < args.count {
                    index += 1
                    token = args[index]
                }
            case "--report-file":
                if index + 1 < args.count {
                    index += 1
                    reportPath = args[index]
                }
            default:
                break
            }
            index += 1
        }

        switch modeFlag {
        case "--check-permission":
            return .checkPermission(reportPath: reportPath)
        case "--request-permission":
            return .requestPermission(reportPath: reportPath)
        case "--send-test":
            return .sendTest(reportPath: reportPath)
        case "--deliver":
            if let runID, let token {
                return .deliver(runID: runID, token: token)
            }
            return .responseOrOrdinary
        default:
            return .responseOrOrdinary
        }
    }
}
