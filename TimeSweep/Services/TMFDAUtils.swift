import Foundation

enum TMFDAUtils {

    static func checkFDA() async throws -> Bool {
        let result = try await AppCommand.shared.run(
            "/usr/bin/tmutil", arguments: ["listbackups"], timeout: .seconds(30)
        )
        let granted = !result.stderr.contains("Full Disk Access")
        DebugLogger.log("checkFDA: tmutil listbackups → \(granted ? "granted" : "denied")")
        if !granted { DebugLogger.log("checkFDA: stderr=\(result.stderr)") }
        return granted
    }

    static func triggerFDAuthorizationPrompt() {
        DebugLogger.log("triggerFDAuthorizationPrompt: touching /.vol and /Volumes/.TMExcludeStore")
        let paths = ["/.vol", "/Volumes/.TMExcludeStore"]
        for path in paths {
            _ = FileManager.default.isReadableFile(atPath: path)
            _ = FileManager.default.contents(atPath: path)
        }
    }

    static func backupStatus() async -> TMUtilTypes.BackupStatus {
        do {
            let result = try await AppCommand.shared.run(
                "/usr/bin/tmutil", arguments: ["status"], timeout: .seconds(10)
            )
            let output = try result.checkedOutput()
            let status = TMUtilTypes.parseBackupStatus(output)
            DebugLogger.log("backupStatus: running=\(status.running) phase=\(status.phase) percent=\(status.percent)")
            return status
        } catch {
            DebugLogger.log("backupStatus: exception → idle (\(error.localizedDescription))")
            return TMUtilTypes.BackupStatus(
                running: false, firstBackup: false,
                phase: "", percent: 0, timeRemaining: 0,
                files: 0, totalFiles: 0
            )
        }
    }
}
