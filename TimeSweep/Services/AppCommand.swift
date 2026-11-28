import Foundation

actor AppCommand {
    static let shared = AppCommand()

    struct Output: Sendable {
        let status: Int32
        let stdout: String
        let stderr: String

        func checkedOutput() throws -> String {
            guard status == 0 else {
                let detail = stderr.isEmpty ? stdout : stderr
                throw Failure.commandFailed(detail.isEmpty ? "Exit status \(status)." : detail)
            }
            return stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    enum Failure: LocalizedError {
        case timedOut(String)
        case commandFailed(String)

        var errorDescription: String? {
            switch self {
            case .timedOut(let command): "\(command) timed out. Check the backup drive and try again."
            case .commandFailed(let message): message
            }
        }
    }

    func run(_ executable: String, arguments: [String], timeout: Duration = .seconds(60)) async throws -> Output {
        try Task.checkCancellation()
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
        )
        defer { try? FileManager.default.removeItem(at: directory) }
        let outputURL = directory.appendingPathComponent("stdout")
        let errorURL = directory.appendingPathComponent("stderr")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        FileManager.default.createFile(atPath: errorURL.path, contents: nil, attributes: [.posixPermissions: 0o600])
        let output = try FileHandle(forWritingTo: outputURL)
        let error = try FileHandle(forWritingTo: errorURL)
        defer {
            try? output.close()
            try? error.close()
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = error
        try process.run()
        try await waitForExit(process, timeout: timeout)
        return Output(
            status: process.terminationStatus,
            stdout: String(data: try Data(contentsOf: outputURL), encoding: .utf8) ?? "",
            stderr: String(data: try Data(contentsOf: errorURL), encoding: .utf8) ?? ""
        )
    }

    private func waitForExit(_ process: Process, timeout: Duration) async throws {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        do {
            while process.isRunning {
                try Task.checkCancellation()
                guard ContinuousClock.now < deadline else {
                    throw Failure.timedOut(process.executableURL?.lastPathComponent ?? "Command")
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            try Task.checkCancellation()
        } catch {
            if process.isRunning {
                kill(process.processIdentifier, SIGKILL)
                await Task.detached {
                    let cleanupDeadline = ContinuousClock.now.advanced(by: .seconds(2))
                    while process.isRunning, ContinuousClock.now < cleanupDeadline {
                        try? await Task.sleep(for: .milliseconds(20))
                    }
                }.value
            }
            throw error
        }
    }
}
