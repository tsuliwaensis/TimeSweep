import Foundation

final class HelperDaemon: NSObject, NSXPCListenerDelegate, HelperProtocol {
    private let listener: NSXPCListener
    private let scheduler: TrimScheduler
    private let callerProvider: (@Sendable () -> XPCCallerIdentity)?

    init(
        listener: NSXPCListener = NSXPCListener(machServiceName: "com.rhpt.TimeSweepHelper"),
        scheduler: TrimScheduler = TrimScheduler(),
        callerProvider: (@Sendable () -> XPCCallerIdentity)? = nil
    ) {
        self.listener = listener
        self.scheduler = scheduler
        self.callerProvider = callerProvider
        super.init()
        listener.delegate = self
    }

    func start() {
        Task { await scheduler.serve() }
        listener.resume()
        RunLoop.current.run()
    }

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection connection: NSXPCConnection) -> Bool {
        connection.exportedInterface = NSXPCInterface(with: HelperProtocol.self)
        connection.exportedObject = self
        connection.resume()
        return true
    }

    func ping(withReply reply: @escaping (Bool) -> Void) {
        reply(true)
    }

    func version(withReply reply: @escaping (String) -> Void) {
        reply(ScheduleWire.helperVersion)
    }

    func deleteBackups(_ backups: [[String: String]], withReply reply: @escaping ([String: String]) -> Void) {
        Task { reply(await scheduler.deleteManually(backups)) }
    }

    func scheduleRequest(_ request: [String: String], withReply reply: @escaping ([String: String]) -> Void) {
        let currentConnection = NSXPCConnection.current()
        let capturedCaller = callerProvider?() ?? XPCCallerIdentity(
            uid: currentConnection?.effectiveUserIdentifier ?? geteuid(),
            gid: currentConnection?.effectiveGroupIdentifier ?? getegid(),
            pid: currentConnection?.processIdentifier ?? 0
        )

        Task {
            do {
                await scheduler.load()
                let response = try await handleScheduleAction(request, caller: capturedCaller)
                reply(["payload": response])
            } catch {
                reply(["error": error.localizedDescription])
            }
        }
    }

    private func handleScheduleAction(
        _ request: [String: String],
        caller: XPCCallerIdentity
    ) async throws -> String {
        let action = request["action"] ?? ""
        if ["save", "run", "clear", "configureNotifications", "disableNotifications"].contains(action) {
            guard ScheduleAuthorization.validate(request["authorization"] ?? "") else {
                throw ScheduleError.message("Administrator authorization is required.")
            }
        }

        switch action {
        case "destinations":
            return try ScheduleWire.encode(await scheduler.destinations())
        case "claimNotification":
            let claim = try ScheduleWire.decode(NotificationClaimRequest.self, from: request["payload"] ?? "")
            return try ScheduleWire.encode(await scheduler.claimNotification(claim, caller: caller))
        case "acknowledgeNotification":
            let ack = try ScheduleWire.decode(NotificationAcknowledgeRequest.self, from: request["payload"] ?? "")
            try await scheduler.acknowledgeNotification(ack, caller: caller)
            return ""
        case "state":
            break
        case "save":
            let schedule = try ScheduleWire.decode(TrimSchedule.self, from: request["payload"] ?? "")
            try await scheduler.configure(schedule)
        case "run":
            try await scheduler.runNow()
        case "clear":
            try await scheduler.clearHistory()
        case "configureNotifications":
            let config = try ScheduleWire.decode(NotificationRegistrationPayload.self, from: request["payload"] ?? "")
            try await scheduler.configureNotifications(config, caller: caller)
        case "refreshNotificationPath":
            let config = try ScheduleWire.decode(NotificationRegistrationPayload.self, from: request["payload"] ?? "")
            try await scheduler.refreshNotificationRegistration(config, caller: caller)
        case "disableNotifications":
            await scheduler.disableNotificationsForMaintenance()
        default:
            throw ScheduleError.message("Unknown schedule request.")
        }
        return try ScheduleWire.encode(await scheduler.snapshot())
    }
}
