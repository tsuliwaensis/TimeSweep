import Foundation

protocol HelperCommandRunning: Sendable {
    func run(_ executable: String, _ arguments: [String]) async throws -> Data
}

struct HelperCommand: HelperCommandRunning {
    func run(_ executable: String, _ arguments: [String]) async throws -> Data {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let outputURL = directory.appendingPathComponent("output")
        let errorURL = directory.appendingPathComponent("error")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        FileManager.default.createFile(atPath: errorURL.path, contents: nil)
        let output = try FileHandle(forWritingTo: outputURL)
        let error = try FileHandle(forWritingTo: errorURL)
        defer {
            try? output.close()
            try? error.close()
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = output
        process.standardError = error
        try process.run()
        let deadline = ContinuousClock.now.advanced(by: .seconds(180))
        while process.isRunning {
            if Task.isCancelled || ContinuousClock.now >= deadline {
                kill(process.processIdentifier, SIGKILL)
                process.waitUntilExit()
                throw ScheduleError.message("Command timed out or was cancelled: \(executable)")
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        let data = try Data(contentsOf: outputURL)
        guard process.terminationStatus == 0 else {
            let errorData = try Data(contentsOf: errorURL)
            let message = String(data: errorData.isEmpty ? data : errorData, encoding: .utf8) ?? "Command failed."
            let detail = message.isEmpty ? "Command failed with exit code \(process.terminationStatus)." : message
            throw ScheduleError.message(String(detail.prefix(2_000)))
        }
        return data
    }
}
