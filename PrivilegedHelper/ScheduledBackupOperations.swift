import Foundation

struct ScheduledSnapshot: Sendable {
    let name: String
    let uuid: String
    let date: Date

    static func parse(_ entry: [String: Any]) -> Self? {
        guard let name = entry["SnapshotName"] as? String ?? entry["Name"] as? String,
              let uuid = entry["SnapshotUUID"] as? String, UUID(uuidString: uuid) != nil,
              name.range(
                of: #"^com\.apple\.TimeMachine\.\d{4}-\d{2}-\d{2}-\d{6}\.backup$"#,
                options: .regularExpression
              ) != nil else { return nil }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        formatter.isLenient = false
        let stamp = String(name.dropFirst("com.apple.TimeMachine.".count).dropLast(".backup".count))
        guard let date = formatter.date(from: stamp), formatter.string(from: date) == stamp else { return nil }
        return Self(name: name, uuid: uuid, date: date)
    }

    static func candidates(_ snapshots: [Self], cutoff: Date) -> [Self] {
        guard let newest = snapshots.map(\.date).max() else { return [] }
        return snapshots.filter { $0.date < cutoff && $0.date < newest }.sorted { $0.date < $1.date }
    }
}

struct ScheduledOutcome: Sendable {
    var outcome: String
    var detail: String
    var deleted = 0
    var failed = 0
    var retry = false
}

protocol ScheduledBackupOperating: Sendable {
    func destinations() async throws -> [ScheduledDestination]
    func trim(_ schedule: TrimSchedule, at date: Date) async -> ScheduledOutcome
    func deleteManually(_ backups: [[String: String]]) async -> [String: String]
}

struct ScheduledBackupOperations: ScheduledBackupOperating {
    let command: any HelperCommandRunning

    init(command: any HelperCommandRunning = HelperCommand()) {
        self.command = command
    }

    private var tmutil: String { ProcessInfo.processInfo.environment["TMUTIL"] ?? "/usr/bin/tmutil" }

    private func dictionary(_ data: Data) throws -> [String: Any] {
        guard let result = try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] else {
            throw ScheduleError.message("Could not read backup information.")
        }
        return result
    }

    func destinations() async throws -> [ScheduledDestination] {
        let info = try dictionary(await command.run(tmutil, ["destinationinfo", "-X"]))
        guard let entries = info["Destinations"] as? [[String: Any]] else {
            throw ScheduleError.message("Could not read Time Machine destinations.")
        }
        var result: [ScheduledDestination] = []
        for entry in entries {
            guard let identifier = entry["ID"] as? String, UUID(uuidString: identifier) != nil,
                  let path = entry["MountPoint"] as? String, path.hasPrefix("/Volumes/"),
                  let data = try? await command.run("/usr/sbin/diskutil", ["info", "-plist", path]),
                  let volume = try? dictionary(data),
                  let uuid = Self.backupVolumeUUID(volume, mountPoint: path) else { continue }
            result.append(ScheduledDestination(
                id: identifier, name: entry["Name"] as? String ?? "Time Machine",
                volumeUUID: uuid, mountPoint: path
            ))
        }
        return result
    }

    static func backupVolumeUUID(_ info: [String: Any], mountPoint: String) -> String? {
        guard info["FilesystemType"] as? String == "apfs",
              info["MountPoint"] as? String == mountPoint,
              info["APFSSnapshot"] as? Bool != true,
              info["WritableVolume"] as? Bool == true,
              let uuid = info["VolumeUUID"] as? String, UUID(uuidString: uuid) != nil else { return nil }
        return uuid.uppercased()
    }

    private func backupRunning() async throws -> Bool {
        let data = try await command.run(tmutil, ["status"])
        let output = String(data: data, encoding: .utf8) ?? ""
        guard let start = output.firstIndex(of: "{") else {
            throw ScheduleError.message("Could not determine whether Time Machine is running.")
        }
        let info = try dictionary(Data(output[start...].utf8))
        guard let running = info["Running"], ["0", "1"].contains(String(describing: running)) else {
            throw ScheduleError.message("Could not determine whether Time Machine is running.")
        }
        return String(describing: running) == "1"
    }

    private func snapshots(on volume: String) async throws -> [ScheduledSnapshot] {
        let info = try dictionary(await command.run("/usr/sbin/diskutil", ["apfs", "listSnapshots", "-plist", volume]))
        guard let entries = info["Snapshots"] as? [[String: Any]] else {
            throw ScheduleError.message("Could not read APFS snapshots.")
        }
        return entries.compactMap(ScheduledSnapshot.parse)
    }

    func trim(_ schedule: TrimSchedule, at date: Date) async -> ScheduledOutcome {
        do {
            try schedule.validate()
            guard let destination = try await destinations().first(where: {
                $0.id == schedule.destinationID && $0.volumeUUID == schedule.volumeUUID
            }) else {
                return ScheduledOutcome(
                    outcome: "Skipped", detail: "Selected backup drive unavailable. Retrying in one hour.", retry: true
                )
            }
            guard try await !backupRunning() else {
                return ScheduledOutcome(
                    outcome: "Skipped", detail: "Time Machine is busy. Retrying within one hour.", retry: true
                )
            }
            guard let cutoff = schedule.cutoff(at: date) else {
                throw ScheduleError.message("Could not calculate the retention date.")
            }
            let candidates = ScheduledSnapshot.candidates(
                try await snapshots(on: destination.volumeUUID), cutoff: cutoff
            )
            return await deleteCandidates(candidates, destination: destination)
        } catch {
            return ScheduledOutcome(outcome: "Failed", detail: error.localizedDescription)
        }
    }

    private func deleteCandidates(
        _ candidates: [ScheduledSnapshot], destination: ScheduledDestination
    ) async -> ScheduledOutcome {
        var result = ScheduledOutcome(
            outcome: "Completed", detail: "No eligible backups. The newest backup is always kept."
        )
        var errors: [String] = []
        for snapshot in candidates {
            do {
                guard try await !backupRunning() else {
                    result.outcome = "Deferred"
                    result.retry = true
                    errors.append("Time Machine started a backup. Remaining snapshots will be retried in one hour.")
                    break
                }
                try await delete(snapshot, destination: destination)
                result.deleted += 1
            } catch {
                result.failed += 1
                errors.append("\(snapshot.name): \(error.localizedDescription)")
            }
        }
        if result.failed > 0 { result.outcome = result.deleted > 0 ? "Partial failure" : "Failed" }
        if !candidates.isEmpty {
            result.detail = "\(result.deleted) deleted, \(result.failed) failed. "
                + errors.prefix(5).joined(separator: "\n")
        }
        return result
    }

    private func delete(_ snapshot: ScheduledSnapshot, destination: ScheduledDestination) async throws {
        let info = try dictionary(await command.run("/usr/sbin/diskutil", ["info", "-plist", destination.mountPoint]))
        guard Self.backupVolumeUUID(info, mountPoint: destination.mountPoint) == destination.volumeUUID else {
            throw ScheduleError.message("Backup volume identity changed; deletion stopped.")
        }
        let stamp = String(snapshot.name.dropFirst("com.apple.TimeMachine.".count))
        let root = "/Volumes/.timemachine/\(destination.volumeUUID)"
        let snapshotPath = root + "/" + stamp
        if FileManager.default.fileExists(atPath: snapshotPath) {
            _ = try await command.run("/usr/sbin/diskutil", ["unmount", "force", snapshotPath])
        }
        _ = try await command.run(
            "/usr/sbin/diskutil", ["apfs", "deleteSnapshot", destination.volumeUUID, "-uuid", snapshot.uuid]
        )
    }

    func deleteManually(_ backups: [[String: String]]) async -> [String: String] {
        var results: [String: String] = [:]
        for backup in backups {
            let identifier = backup["id"] ?? "unknown"
            do {
                guard let path = backup["volumePath"], let name = backup["snapshotName"],
                      path.hasPrefix("/Volumes/") else {
                    throw ScheduleError.message("Missing backup volume or snapshot name.")
                }
                let info = try dictionary(await command.run("/usr/sbin/diskutil", ["info", "-plist", path]))
                guard let uuid = Self.backupVolumeUUID(info, mountPoint: path),
                      let snapshot = try await snapshots(on: uuid).first(where: { $0.name == name })
                else {
                    throw ScheduleError.message("Backup snapshot or APFS volume not found.")
                }
                let destination = ScheduledDestination(
                    id: uuid, name: info["VolumeName"] as? String ?? "Backup", volumeUUID: uuid, mountPoint: path
                )
                guard try await !backupRunning() else { throw ScheduleError.message("Time Machine is busy.") }
                try await delete(snapshot, destination: destination)
                results[identifier] = ""
            } catch {
                results[identifier] = error.localizedDescription
            }
        }
        return results
    }
}
