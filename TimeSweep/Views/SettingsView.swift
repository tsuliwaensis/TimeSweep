import SwiftUI

private enum SettingsTab: String, CaseIterable {
    case general = "General"
    case trim = "Trim"
    case autoTrim = "Auto Trim"
    case helper = "Helper"
    case history = "History"

    var icon: String {
        switch self {
        case .trim: "scissors"
        case .autoTrim: "clock.arrow.2.circlepath"
        case .helper: "shield.lefthalf.filled"
        case .general: "gearshape"
        case .history: "clock.arrow.circlepath"
        }
    }
}

struct SettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @Bindable private var settings = SettingsStore.shared
    @Bindable private var autoTrim = AutoTrimService.shared
    @State private var helperStatus: String = "Checking..."
    @State private var helperInstalled = false
    @State private var installedHelperVersion: String?
    @State private var helperWorking = false
    @State private var helperError: String?
    @State private var showClearConfirm = false
    @State private var selectedTab: SettingsTab = .general
    @FocusState private var isTabPickerFocused: Bool

    private func clampedValue(_ value: Int, to unit: TrimUnit) -> Int {
        min(max(value, 1), unit.maxValue)
    }

    var body: some View {
        VStack(spacing: 0) {
            segmentPicker
                .padding(20)
                .background(.bar)
            Form {
                tabContent
            }
            .formStyle(.grouped)
            .toggleStyle(.switch)
        }
        .frame(minWidth: 600, minHeight: 480)
        .tint(.accentColor)
        .defaultFocus($isTabPickerFocused, true)
        .onAppear {
            selectedTab = .general
            isTabPickerFocused = true
            checkHelper()
        }
        .onExitCommand { dismiss() }
        .onChange(of: selectedTab) { _, tab in
            if tab == .helper { checkHelper() }
        }
    }

    private var segmentPicker: some View {
        Picker("Settings category", selection: $selectedTab) {
            ForEach(SettingsTab.allCases, id: \.self) { tab in
                Label(tab.rawValue, systemImage: tab.icon).tag(tab)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .controlSize(.large)
        .focused($isTabPickerFocused)
    }

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case .trim: trimDefaultsTab
        case .autoTrim: ScheduledTrimSettingsView()
        case .helper: helperTab
        case .general: generalTab
        case .history: historyTab
        }
    }

    private var generalTab: some View {
        Section("Startup") {
            Toggle(isOn: $settings.scanBackupsOnLaunch) {
                Text("Scan backups on launch")
                Text("Automatically scan when a Time Machine backup drive is connected and available.")
            }
        }
    }

    // MARK: - Trim Defaults

    private var trimDefaultsTab: some View {
        Group {
            Section {
                LabeledContent("Delete backups older than") {
                    HStack(spacing: 8) {
                        TextField("", value: $settings.trimThresholdValue, format: .number)
                            .labelsHidden()
                            .accessibilityLabel("Retention age")
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 64)
                            .id(settings.trimThresholdValue)
                            .onSubmit {
                                settings.trimThresholdValue = clampedValue(
                                    settings.trimThresholdValue, to: settings.trimThresholdUnit
                                )
                            }
                        Picker("Retention unit", selection: $settings.trimThresholdUnit) {
                            ForEach(TrimUnit.allCases, id: \.self) { unit in
                                Text(unit.rawValue).tag(unit)
                            }
                        }
                        .labelsHidden()
                        .fixedSize()
                    }
                }
            } header: {
                Text("Manual Trimming")
            } footer: {
                Text("\"Trim Now\" will delete snapshots older than this.")
            }

            Section {
                Toggle(
                    isOn: Binding(
                        get: { autoTrim.isNotificationsEnabled },
                        set: { enabled in
                            Task { await autoTrim.configureNotifications(enabled: enabled) }
                        }
                    )
                ) {
                    Text("Notify when auto-trim completes")
                    Text("Works while the app is closed and requires the configured user to be logged in.")
                }
                .disabled(autoTrim.isNotificationWorking)

                LabeledContent("Status") {
                    Text(notificationStatusLabel)
                        .foregroundStyle(.secondary)
                }

                HStack(spacing: 10) {
                    if !autoTrim.isNotificationsEnabled {
                        Button(autoTrim.isRegisteredForAnotherUser
                               ? "Register Current User" : "Enable Notifications") {
                            Task { await autoTrim.configureNotifications(enabled: true) }
                        }
                    }
                    Button("Send Test Notification") {
                        Task { await autoTrim.sendTestNotification() }
                    }
                    if autoTrim.isNotificationWorking {
                        ProgressView().controlSize(.small)
                    }
                }
                .disabled(autoTrim.isNotificationWorking)

                if let message = autoTrim.notificationMessage {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                if let error = autoTrim.state?.notificationError {
                    Text(error)
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            } header: {
                Text("Notifications")
            } footer: {
                Text("Enabling notifications or changing the logged in account requires administrator "
                     + "authorization and notification permission")
            }
            .task {
                await autoTrim.refreshNotificationStatus()
            }
        }
    }

    private var notificationStatusLabel: String {
        if autoTrim.isNotificationsEnabled {
            return "Enabled for your account"
        }
        if autoTrim.isRegisteredForAnotherUser {
            return "Registered to another user account"
        }
        if autoTrim.permissionReport?.status == .denied {
            return "Permission denied in System Settings"
        }
        if autoTrim.isRegisteredForCurrentUser {
            return "Registered (permission setup required)"
        }
        if autoTrim.needsMigrationSetup {
            return "Setup required to enable background alerts"
        }
        return "Off"
    }

    // MARK: - Helper

    private var helperTab: some View {
        Section {
            LabeledContent("Status") {
                Text(helperStatus)
                    .foregroundStyle(.secondary)
            }

            HStack {
                if helperInstalled {
                    if let version = installedHelperVersion,
                       ScheduleWire.needsHelperUpdate(installedVersion: version) {
                        Button("Update Helper") { installHelper() }
                    } else if installedHelperVersion == nil {
                        Button("Check Again") { checkHelper() }
                    }
                    Button("Uninstall Helper", role: .destructive) { uninstallHelper() }
                } else {
                    Button("Install Helper") { installHelper() }
                }
            }
            .disabled(helperWorking)
            if helperWorking { ProgressView().controlSize(.small) }
            if let helperError { Text(helperError).font(.callout).foregroundStyle(.red) }
        } header: {
            Text("Privileged Helper")
        } footer: {
            Text("The helper deletes backups and runs your saved schedule while the app is closed. "
                 + "Installing or updating it requires administrator authorization.")
        }
    }

    // MARK: - History

    private var historyTab: some View {
        Group {
            ScheduledTrimHistoryView()
            Section("Manual Trimming") {
                if let date = settings.lastTrimDate {
                    LabeledContent("Last manual trim") {
                        Text(date.formatted(date: .long, time: .shortened))
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent("Result") {
                        Text(settings.lastTrimSummary)
                            .foregroundStyle(.secondary)
                    }
                    Button("Clear Manual History", role: .destructive) {
                        showClearConfirm = true
                    }
                    .confirmationDialog(
                        "Clear trim history?",
                        isPresented: $showClearConfirm
                    ) {
                        Button("Clear", role: .destructive) { settings.clearTrimHistory() }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("The last trim date and summary will be removed.")
                    }
                } else {
                    Label("No manual trims recorded yet", systemImage: "clock")
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    // MARK: - Helper Actions

    private func checkHelper() {
        guard !helperWorking else { return }
        helperWorking = true
        Task {
            defer { helperWorking = false }
            await refreshHelperStatus()
        }
    }

    private func refreshHelperStatus() async {
        let client = HelperClient()
        helperInstalled = client.isInstalled
        installedHelperVersion = nil
        helperError = nil
        guard helperInstalled else {
            helperStatus = "Not installed"
            return
        }
        do {
            let version = try await client.version()
            installedHelperVersion = version
            helperStatus = ScheduleWire.needsHelperUpdate(installedVersion: version)
                ? "Version \(version) (update available)" : "Version \(version) (up to date)"
        } catch {
            helperStatus = "Installed; version unavailable"
            helperError = error.localizedDescription
        }
    }

    private func installHelper() {
        guard !helperWorking else { return }
        helperWorking = true
        Task {
            defer { helperWorking = false }
            let client = HelperClient()
            do {
                try await client.installOrUpdate()
                await refreshHelperStatus()
                await AutoTrimService.shared.refresh()
            } catch {
                await refreshHelperStatus()
                helperError = "Install failed: \(error.localizedDescription)"
            }
        }
    }

    private func uninstallHelper() {
        guard !helperWorking else { return }
        helperWorking = true
        Task {
            defer { helperWorking = false }
            let client = HelperClient()
            do {
                try await client.uninstall()
                await refreshHelperStatus()
                await AutoTrimService.shared.refresh()
            } catch {
                await refreshHelperStatus()
                helperError = "Uninstall failed: \(error.localizedDescription)"
            }
        }
    }
}
