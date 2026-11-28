import SwiftUI

struct ScheduledTrimHistoryView: View {
    @Bindable private var service = AutoTrimService.shared
    @State private var confirmClear = false

    var body: some View {
        Section {
            if let error = service.errorMessage {
                Text(error).foregroundStyle(.red).font(.callout)
            }
            if let history = service.state?.history, !history.isEmpty {
                ForEach(history) { run in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(run.startedAt.formatted(date: .abbreviated, time: .shortened))
                            Spacer()
                            Text(run.outcome).fontWeight(.medium)
                        }
                        Text("\(run.destinationName) \u{00B7} \(run.trigger)")
                            .font(.caption).foregroundStyle(.secondary)
                        Text(run.detail).font(.callout).textSelection(.enabled)
                        if let notification = run.notification, notification.status != .disabled {
                            Text(notificationLine(for: notification))
                                .font(.caption)
                                .foregroundStyle(notification.status == .failed ? .orange : .secondary)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.vertical, 4)
                }
            } else {
                Label {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("No scheduled runs yet")
                        Text("Configure a schedule in Auto Trim to see its results here.")
                            .font(.callout).foregroundStyle(.secondary)
                    }
                } icon: {
                    Image(systemName: "clock.arrow.circlepath").foregroundStyle(.secondary)
                }
            }
            HStack {
                Button("Refresh", systemImage: "arrow.clockwise") { Task { await service.refresh() } }
                    .disabled(service.isWorking)
                Spacer()
                if let history = service.state?.history, !history.isEmpty {
                    Button("Clear Scheduled History", role: .destructive) { confirmClear = true }
                        .disabled(service.isWorking || service.isRunning)
                }
            }
        } header: {
            Text("Scheduled Runs")
        } footer: {
            Text("The most recent 100 runs are kept, including skipped and failed runs.")
        }
        .task {
            while !Task.isCancelled {
                await service.refresh()
                try? await Task.sleep(for: .seconds(10))
            }
        }
        .confirmationDialog("Clear scheduled-run history?", isPresented: $confirmClear) {
            Button("Clear", role: .destructive) { Task { await service.clearHistory() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Run records will be removed. Your schedule and backups will be unchanged.")
        }
    }

    private func notificationLine(for notification: NotificationDeliveryRecord) -> String {
        let base = "Notification: \(notification.status.rawValue)"
        guard !notification.detail.isEmpty else { return base }
        return "\(base) \u{2014} \(notification.detail)"
    }
}
