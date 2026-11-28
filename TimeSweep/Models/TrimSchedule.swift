import Foundation

enum TrimUnit: String, CaseIterable, Codable, Sendable {
    case days = "Days"
    case weeks = "Weeks"
    case months = "Months"

    var maxValue: Int {
        switch self {
        case .days: 90
        case .weeks: 52
        case .months: 24
        }
    }

    func displayName(count: Int) -> String {
        let base: String
        switch self {
        case .days: base = "day"
        case .weeks: base = "week"
        case .months: base = "month"
        }
        return count == 1 ? base : "\(base)s"
    }

    func cutoffDate(byAdding value: Int, to date: Date = Date()) -> Date {
        let calendar = Calendar.current
        switch self {
        case .days:
            return calendar.date(byAdding: .day, value: -value, to: date) ?? date
        case .weeks:
            return calendar.date(byAdding: .day, value: -value * 7, to: date) ?? date
        case .months:
            return calendar.date(byAdding: .month, value: -value, to: date) ?? date
        }
    }
}

struct TrimSchedule: Codable, Equatable, Sendable {
    enum Frequency: String, CaseIterable, Codable, Sendable {
        case daily = "Daily"
        case weekly = "Weekly"
        case monthly = "Monthly"
    }

    var enabled = false
    var frequency: Frequency = .daily
    var hour = 9
    var minute = 0
    var weekday = 1
    var dayOfMonth = 1
    var timeZoneIdentifier = TimeZone.current.identifier
    var retentionValue = 90
    var retentionUnit: TrimUnit = .days
    var destinationID = ""
    var volumeUUID = ""
    var destinationName = ""

    private enum CodingKeys: String, CodingKey {
        case enabled, frequency, hour, minute, weekday, dayOfMonth, timeZoneIdentifier
        case retentionValue, retentionUnit, destinationID, volumeUUID, destinationName
    }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try values.decode(Bool.self, forKey: .enabled)
        frequency = try values.decode(Frequency.self, forKey: .frequency)
        hour = try values.decode(Int.self, forKey: .hour)
        minute = try values.decode(Int.self, forKey: .minute)
        weekday = try values.decode(Int.self, forKey: .weekday)
        dayOfMonth = try values.decodeIfPresent(Int.self, forKey: .dayOfMonth) ?? 1
        timeZoneIdentifier = try values.decode(String.self, forKey: .timeZoneIdentifier)
        retentionValue = try values.decode(Int.self, forKey: .retentionValue)
        retentionUnit = try values.decode(TrimUnit.self, forKey: .retentionUnit)
        destinationID = try values.decode(String.self, forKey: .destinationID)
        volumeUUID = try values.decode(String.self, forKey: .volumeUUID)
        destinationName = try values.decode(String.self, forKey: .destinationName)
    }

    func validate() throws {
        guard (0...23).contains(hour), (0...59).contains(minute), (1...7).contains(weekday),
              (1...31).contains(dayOfMonth),
              (1...retentionUnit.maxValue).contains(retentionValue),
              TimeZone(identifier: timeZoneIdentifier) != nil else {
            throw ScheduleError.message("Invalid schedule or retention period.")
        }
        if enabled {
            guard UUID(uuidString: destinationID) != nil, UUID(uuidString: volumeUUID) != nil else {
                throw ScheduleError.message("Choose a connected Time Machine backup destination.")
            }
        }
    }

    func nextRun(after date: Date) -> Date? {
        guard enabled, (try? validate()) != nil,
              let timeZone = TimeZone(identifier: timeZoneIdentifier) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        if frequency == .monthly { return nextMonthlyRun(after: date, calendar: calendar) }
        var components = DateComponents(hour: hour, minute: minute, second: 0)
        if frequency == .weekly { components.weekday = weekday }
        return calendar.nextDate(
            after: date, matching: components, matchingPolicy: .nextTime,
            repeatedTimePolicy: .first, direction: .forward
        )
    }

    private func nextMonthlyRun(after date: Date, calendar: Calendar) -> Date? {
        guard let monthStart = calendar.dateInterval(of: .month, for: date)?.start else { return nil }
        for offset in 0...1 {
            guard let month = calendar.date(byAdding: .month, value: offset, to: monthStart),
                  let days = calendar.range(of: .day, in: .month, for: month),
                  let day = calendar.date(byAdding: .day, value: min(dayOfMonth, days.count) - 1, to: month),
                  let candidate = calendar.date(
                    bySettingHour: hour, minute: minute, second: 0, of: day,
                    matchingPolicy: .nextTime, repeatedTimePolicy: .first
                  ) else { continue }
            if candidate > date { return candidate }
        }
        return nil
    }

    func cutoff(at date: Date) -> Date? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: timeZoneIdentifier) ?? .current
        switch retentionUnit {
        case .days: return calendar.date(byAdding: .day, value: -retentionValue, to: date)
        case .weeks: return calendar.date(byAdding: .day, value: -7 * retentionValue, to: date)
        case .months: return calendar.date(byAdding: .month, value: -retentionValue, to: date)
        }
    }
}

struct ScheduledDestination: Codable, Identifiable, Equatable, Sendable {
    let id: String
    let name: String
    let volumeUUID: String
    let mountPoint: String
}

struct ScheduledRun: Codable, Identifiable, Equatable, Sendable {
    var id = UUID().uuidString
    var startedAt: Date
    var finishedAt: Date?
    var destinationName: String
    var trigger: String
    var outcome = "Running"
    var deleted = 0
    var failed = 0
    var detail = "Scanning backups."
    var notification: NotificationDeliveryRecord?
}

struct SchedulerState: Codable, Equatable, Sendable {
    var schedule = TrimSchedule()
    var nextRun: Date?
    var history: [ScheduledRun] = []
    var isBusy = false
    var notifications = NotificationConfiguration()
    var notificationError: String?

    private enum CodingKeys: String, CodingKey {
        case schedule, nextRun, history, isBusy, notifications, notificationError
    }

    init() {}

    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        schedule = try values.decodeIfPresent(TrimSchedule.self, forKey: .schedule) ?? TrimSchedule()
        nextRun = try values.decodeIfPresent(Date.self, forKey: .nextRun)
        history = try values.decodeIfPresent([ScheduledRun].self, forKey: .history) ?? []
        isBusy = try values.decodeIfPresent(Bool.self, forKey: .isBusy) ?? false
        notifications = try values.decodeIfPresent(NotificationConfiguration.self, forKey: .notifications)
            ?? NotificationConfiguration()
        notificationError = try values.decodeIfPresent(String.self, forKey: .notificationError)
    }

    func sanitized() -> Self {
        var copy = self
        for index in copy.history.indices {
            copy.history[index].notification = copy.history[index].notification?.sanitized()
        }
        return copy
    }

    mutating func recoverInterruptedRun(at date: Date) {
        for index in history.indices {
            if history[index].finishedAt == nil {
                history[index].finishedAt = date
                history[index].outcome = "Interrupted"
                history[index].detail = "The helper stopped during this run. Check the backup drive before retrying."
                if history[index].notification != nil {
                    history[index].notification = NotificationDeliveryRecord(
                        status: .skipped,
                        detail: "Run was interrupted before completion.",
                        updatedAt: date
                    )
                }
            } else if let status = history[index].notification?.status,
                      status == .pending || status == .claimed {
                history[index].notification = NotificationDeliveryRecord(
                    status: .failed,
                    detail: "Notification delivery was interrupted when the helper restarted.",
                    updatedAt: date
                )
            }
        }
    }
}

enum ScheduleError: Error, LocalizedError {
    case message(String)

    var errorDescription: String? {
        switch self {
        case .message(let message): return message
        }
    }
}

enum ScheduleWire {
    static let helperVersion = "2.3.1"

    static func needsHelperUpdate(installedVersion: String) -> Bool {
        installedVersion.compare(helperVersion, options: .numeric) == .orderedAscending
    }

    static func supportsScheduling(_ version: String) -> Bool {
        version.compare("2.0", options: .numeric) != .orderedAscending
    }

    static func supportsMonthlyScheduling(_ version: String) -> Bool {
        version.compare("2.1", options: .numeric) != .orderedAscending
    }

    static func supportsNotifications(_ version: String) -> Bool {
        version.compare("2.2", options: .numeric) != .orderedAscending
    }

    static func encode<T: Encodable>(_ value: T) throws -> String {
        guard let string = String(data: try JSONEncoder().encode(value), encoding: .utf8) else {
            throw ScheduleError.message("Could not encode schedule data.")
        }
        return string
    }

    static func decode<T: Decodable>(_ type: T.Type, from string: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(string.utf8))
    }
}
