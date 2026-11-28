import SwiftUI

struct ScheduledTrimSettingsView: View {
    @Bindable private var service = AutoTrimService.shared
    @State private var draft = TrimSchedule()
    @State private var loaded = false
    @State private var confirmRun = false

    private var changed: Bool { draft != service.state?.schedule }

    private var time: Binding<Date> {
        Binding {
            Calendar.current.date(from: DateComponents(hour: draft.hour, minute: draft.minute)) ?? Date()
        } set: { value in
            draft.hour = Calendar.current.component(.hour, from: value)
            draft.minute = Calendar.current.component(.minute, from: value)
        }
    }

    var body: some View {
        Group {
            Section("Automatic Trimming") {
                Toggle(isOn: $draft.enabled) {
                    Text("Enable automatic trimming")
                    Text("Runs in the background even when TimeSweep is closed.")
                }
            }
            .task { await loadSchedule() }
            if draft.enabled { scheduleControls }
            Section {
                status
                if let error = service.errorMessage {
                    Text(error).font(.callout).foregroundStyle(.red).textSelection(.enabled)
                }
                scheduleActions
            } header: {
                Text("Schedule Status")
            } footer: {
                Text("Save to apply changes. Administrator authorization is required.")
            }
        }
    }

    private var scheduleActions: some View {
        HStack {
            Button("Run Now") { confirmRun = true }
                .disabled(
                    changed || service.state?.schedule.enabled != true || service.isWorking || service.isRunning
                )
            Spacer()
            if service.isWorking { ProgressView().controlSize(.small) }
            Button("Save Schedule") {
                Task {
                    if await service.save(draft), let saved = service.state?.schedule { draft = saved }
                }
            }
            .buttonStyle(.borderedProminent)
            .keyboardShortcut("s", modifiers: .command)
            .disabled(!loaded || !changed || service.isWorking || service.isRunning)
        }
        .confirmationDialog("Run the saved trim schedule now?", isPresented: $confirmRun) {
            Button("Trim Backups", role: .destructive) { Task { await service.runNow() } }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Eligible backups on \(draft.destinationName) will be permanently deleted. The newest backup is kept.")
        }
    }

    private var scheduleControls: some View {
        Group {
            timingControls
            Section {
                destinationPicker
                LabeledContent("Delete backups older than") {
                    HStack(spacing: 8) {
                        TextField("", value: $draft.retentionValue, format: .number)
                            .labelsHidden()
                            .accessibilityLabel("Retention age")
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 64)
                        Picker("Retention unit", selection: $draft.retentionUnit) {
                            ForEach(TrimUnit.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            } header: {
                Text("Backups")
            } footer: {
                Text("Keeps the newest backup. An unavailable drive or active backup is retried in an hour.")
            }
        }
    }

    private var timingControls: some View {
        Section {
            Picker("Frequency", selection: $draft.frequency) {
                ForEach(TrimSchedule.Frequency.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            if draft.frequency == .weekly {
                Picker("Day", selection: $draft.weekday) {
                    ForEach(1...7, id: \.self) { day in Text(Calendar.current.weekdaySymbols[day - 1]).tag(day) }
                }
            }
            if draft.frequency == .monthly {
                Picker("Day of month", selection: $draft.dayOfMonth) {
                    ForEach(1...31, id: \.self) { day in Text("\(day)").tag(day) }
                }
                Text("For shorter months, runs on the last day of the month.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            DatePicker("Time", selection: time, displayedComponents: .hourAndMinute)
            LabeledContent("Time zone", value: draft.timeZoneIdentifier)
            if draft.timeZoneIdentifier != TimeZone.current.identifier {
                Button("Use Current Time Zone") { draft.timeZoneIdentifier = TimeZone.current.identifier }
            }
        } header: {
            Text("Schedule")
        } footer: {
            Text("Missed runs resume after wake or restart.")
        }
    }

    private var destinationPicker: some View {
        HStack {
            Picker("Backup drive", selection: $draft.destinationID) {
                Text("Choose a drive").tag("")
                ForEach(service.destinations) { Text($0.name).tag($0.id) }
                if !draft.destinationID.isEmpty
                    && !service.destinations.contains(where: { $0.id == draft.destinationID }) {
                    Text("\(draft.destinationName) (unavailable)").tag(draft.destinationID)
                }
            }
            .onChange(of: draft.destinationID) { _, identifier in
                guard let destination = service.destinations.first(where: { $0.id == identifier }) else { return }
                draft.destinationName = destination.name
                draft.volumeUUID = destination.volumeUUID
            }
            Button {
                Task { await service.loadDestinations() }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .nativeToolTip("Refresh connected Time Machine drives")
            .accessibilityLabel("Refresh backup drives")
        }
    }

    private var status: some View {
        VStack(alignment: .leading, spacing: 4) {
            if service.errorMessage != nil {
                Text("Schedule status unavailable.")
            } else if service.isRunning {
                Label("Trim in progress. See History for the outcome.", systemImage: "clock")
            } else if let next = service.state?.nextRun, service.state?.schedule.enabled == true {
                Text("Next run: \(next.formatted(date: .abbreviated, time: .shortened))")
            } else {
                Text("Background schedule is off.")
            }
        }
        .font(.callout)
        .foregroundStyle(.secondary)
    }

    private func loadSchedule() async {
        await service.refresh()
        if let schedule = service.state?.schedule {
            draft = schedule
            if schedule.destinationID.isEmpty {
                draft.retentionValue = SettingsStore.shared.autoTrimThresholdValue
                draft.retentionUnit = SettingsStore.shared.autoTrimThresholdUnit
            }
        }
        loaded = service.state != nil
        await service.loadDestinations()
    }
}
