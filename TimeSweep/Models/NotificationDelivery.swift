import Foundation

enum NotificationDeliveryStatus: String, Codable, Equatable, Sendable {
    case disabled = "Disabled"
    case pending = "Pending"
    case claimed = "Claimed"
    case submitted = "Submitted"
    case skipped = "Skipped"
    case failed = "Failed"
}

struct NotificationDeliveryRecord: Codable, Equatable, Sendable {
    var status: NotificationDeliveryStatus
    var detail = ""
    var updatedAt: Date?
    var claimToken: String?
    var claimExpiresAt: Date?

    init(
        status: NotificationDeliveryStatus,
        detail: String = "",
        updatedAt: Date? = nil,
        claimToken: String? = nil,
        claimExpiresAt: Date? = nil
    ) {
        self.status = status
        self.detail = detail
        self.updatedAt = updatedAt
        self.claimToken = claimToken
        self.claimExpiresAt = claimExpiresAt
    }

    func sanitized() -> Self {
        Self(status: status, detail: detail, updatedAt: updatedAt)
    }
}

struct NotificationConfiguration: Codable, Equatable, Sendable {
    static let currentSchemaVersion = 1
    static let mainBundleIdentifier = "com.rhpt.TimeSweep"
    static let notifierBundleIdentifier = "com.rhpt.TimeSweep.notifications"
    static let nestedAppRelativePath = "Contents/Helpers/TimeSweep Notifications.app"
    static let nestedExecutableRelativePath =
        "Contents/Helpers/TimeSweep Notifications.app/Contents/MacOS/TimeSweepNotifications"

    var schemaVersion = Self.currentSchemaVersion
    var enabled = false
    var recipientUID: UInt32?
    var recipientGID: UInt32?
    var parentAppPath = ""

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, enabled, recipientUID, recipientGID, parentAppPath
    }

    init(
        schemaVersion: Int = Self.currentSchemaVersion,
        enabled: Bool = false,
        recipientUID: UInt32? = nil,
        recipientGID: UInt32? = nil,
        parentAppPath: String = ""
    ) {
        self.schemaVersion = schemaVersion
        self.enabled = enabled
        self.recipientUID = recipientUID
        self.recipientGID = recipientGID
        self.parentAppPath = parentAppPath
    }

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schemaVersion = try values.decodeIfPresent(Int.self, forKey: .schemaVersion) ?? Self.currentSchemaVersion
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? false
        recipientUID = try values.decodeIfPresent(UInt32.self, forKey: .recipientUID)
        recipientGID = try values.decodeIfPresent(UInt32.self, forKey: .recipientGID)
        parentAppPath = try values.decodeIfPresent(String.self, forKey: .parentAppPath) ?? ""
    }

    var nestedAppPath: String {
        guard !parentAppPath.isEmpty else { return "" }
        return (parentAppPath as NSString).appendingPathComponent(Self.nestedAppRelativePath)
    }

    var nestedExecutablePath: String {
        guard !parentAppPath.isEmpty else { return "" }
        return (parentAppPath as NSString).appendingPathComponent(Self.nestedExecutableRelativePath)
    }

    static func isPersistentAppLocation(_ path: String) -> Bool {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed == path,
              path.hasPrefix("/"),
              path.hasSuffix(".app"),
              !path.components(separatedBy: "/").contains(".."),
              !path.hasPrefix("/Volumes/"),
              !path.contains("/AppTranslocation/"),
              !path.hasPrefix("/tmp/"),
              !path.hasPrefix("/private/tmp/"),
              !path.hasPrefix("/var/tmp/"),
              !path.hasPrefix("/private/var/tmp/"),
              !path.hasPrefix("/var/folders/"),
              !path.hasPrefix("/private/var/folders/") else {
            return false
        }
        return true
    }

    static func parentAppURL(fromNotifierBundle notifierURL: URL) -> URL? {
        guard notifierURL.isFileURL else { return nil }
        let notifier = notifierURL.standardizedFileURL
        let helpers = notifier.deletingLastPathComponent()
        let contents = helpers.deletingLastPathComponent()
        let parent = contents.deletingLastPathComponent()
        guard notifier.lastPathComponent == "TimeSweep Notifications.app",
              helpers.lastPathComponent == "Helpers",
              contents.lastPathComponent == "Contents",
              parent.pathExtension == "app" else { return nil }
        return parent
    }

    func validate() throws {
        guard schemaVersion >= 1 else {
            throw ScheduleError.message("Invalid notification configuration version.")
        }
        if enabled {
            guard let recipientUID, recipientUID > 0, recipientGID != nil else {
                throw ScheduleError.message("Notification recipient account is required.")
            }
            guard Self.isPersistentAppLocation(parentAppPath) else {
                throw ScheduleError.message(
                    "Install TimeSweep in Applications before enabling background notifications."
                )
            }
        }
    }
}

struct NotificationRegistrationPayload: Codable, Equatable, Sendable {
    var enabled: Bool
    var parentAppPath: String
}

struct NotificationClaimRequest: Codable, Equatable, Sendable {
    let runID: String
    let claimToken: String
}

struct NotificationAcknowledgeRequest: Codable, Equatable, Sendable {
    let runID: String
    let claimToken: String
    let submitted: Bool
    let detail: String
}

struct NotificationPayload: Codable, Equatable, Sendable {
    let runID: String
    let destinationName: String
    let trigger: String
    let outcome: String
    let deleted: Int
    let failed: Int
    let title: String
    let body: String

    init(run: ScheduledRun) {
        let destination = run.destinationName.isEmpty ? "Time Machine" : run.destinationName
        self.runID = run.id
        self.destinationName = destination
        self.trigger = run.trigger
        self.outcome = run.outcome
        self.deleted = run.deleted
        self.failed = run.failed
        self.title = "Auto Trim: \(run.outcome)"
        self.body = "\(destination) \u{00B7} \(run.deleted) deleted, \(run.failed) failed."
    }
}

struct NotificationPermissionReport: Codable, Equatable, Sendable {
    enum Status: String, Codable, Equatable, Sendable {
        case notDetermined = "Not Determined"
        case denied = "Denied"
        case authorized = "Authorized"
        case provisional = "Provisional"
        case error = "Error"
    }

    let status: Status
    let detail: String

    var isAuthorized: Bool {
        status == .authorized || status == .provisional
    }
}
