import Foundation

private final class NotifierResumptionFlag {
    private var resumed = false
    private let lock = NSLock()

    func tryResume() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !resumed else { return false }
        resumed = true
        return true
    }
}

actor NotificationClient {
    private let machServiceName = "com.rhpt.TimeSweepHelper"

    func claim(runID: String, claimToken: String) async throws -> NotificationPayload {
        let request = NotificationClaimRequest(runID: runID, claimToken: claimToken)
        let response = try await send(action: "claimNotification", payload: try ScheduleWire.encode(request))
        return try ScheduleWire.decode(NotificationPayload.self, from: response)
    }

    func acknowledge(runID: String, claimToken: String, submitted: Bool, detail: String) async throws {
        let request = NotificationAcknowledgeRequest(
            runID: runID,
            claimToken: claimToken,
            submitted: submitted,
            detail: detail
        )
        _ = try await send(action: "acknowledgeNotification", payload: try ScheduleWire.encode(request))
    }

    private func send(action: String, payload: String) async throws -> String {
        let connection = NSXPCConnection(machServiceName: machServiceName, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: HelperProtocol.self)
        connection.resume()
        defer { connection.invalidate() }

        let response: [String: String] = try await withCheckedThrowingContinuation { continuation in
            let flag = NotifierResumptionFlag()
            let proxy = connection.remoteObjectProxyWithErrorHandler { error in
                if flag.tryResume() {
                    continuation.resume(throwing: ScheduleError.message(error.localizedDescription))
                }
            } as? HelperProtocol

            guard let proxy else {
                if flag.tryResume() {
                    continuation.resume(throwing: ScheduleError.message("Could not connect to helper."))
                }
                return
            }

            proxy.scheduleRequest(["action": action, "payload": payload]) { reply in
                if flag.tryResume() {
                    continuation.resume(returning: reply)
                }
            }

            Task {
                try? await Task.sleep(for: .seconds(10))
                if flag.tryResume() {
                    continuation.resume(throwing: ScheduleError.message("Notification XPC request timed out."))
                }
            }
        }

        if let error = response["error"] {
            throw ScheduleError.message(error)
        }
        guard let result = response["payload"] else {
            throw ScheduleError.message("Invalid helper notification response.")
        }
        return result
    }
}
