import SwiftUI

@main
struct TimeSweepApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var viewModel = BackupViewModel()

    var body: some Scene {
        WindowGroup(id: "main") {
            ContentView()
                .environment(viewModel)
                .frame(minWidth: 720, minHeight: 520)
        }
        .windowResizability(.contentMinSize)
        .commands {
            SettingsWindowCommands()

            AboutWindowCommands()

            CommandGroup(replacing: .help) {
                Button("License") {
                    LicenseWindowController.shared.showLicense()
                }
            }
            CommandGroup(replacing: .sidebar) {}
            CommandGroup(replacing: .toolbar) {}

            CommandGroup(before: .windowArrangement) {
                Button("Open Main Window") {
                    WindowSetup.showMainWindow()
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
                Divider()
            }

            CommandGroup(replacing: .newItem) {
                Button("Scan Backups") {
                    Task { await viewModel.checkPermissionsAndScan() }
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(viewModel.state != .ready && viewModel.state != .scanned)
            }

            CommandMenu("Actions") {
                Button("Trim Now\u{2026}") {
                    WindowSetup.showMainWindow()
                    NotificationCenter.default.post(name: NSNotification.Name("openTrimNow"), object: nil)
                }
                .keyboardShortcut("t", modifiers: [.command, .shift])
                .disabled(viewModel.state != .ready && viewModel.state != .scanned)

                Divider()

                Button("Preview Deletion") {
                    viewModel.computePreview()
                }
                .keyboardShortcut("p", modifiers: .command)
                .disabled(viewModel.state != .scanned)

                Button("Execute Deletion") {
                    Task { await viewModel.executeDeletion() }
                }
                .keyboardShortcut(.delete, modifiers: [.command, .shift])
                .disabled(viewModel.state != .scanned)
            }
        }

        Window("Settings", id: "settings") {
            SettingsView()
        }
        .windowStyle(.titleBar)
        .windowResizability(.contentMinSize)
        .defaultSize(width: 600, height: 560)

        Window("About TimeSweep", id: "about") {
            AboutView()
        }
        .windowResizability(.contentSize)
        .defaultPosition(.center)
    }
}

private struct AboutWindowCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appInfo) {
            Button("About TimeSweep") {
                openWindow(id: "about")
            }
        }
    }
}

private struct AboutView: View {
    private let bundle = Bundle.main

    var body: some View {
        VStack(spacing: 16) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable()
                .scaledToFit()
                .frame(width: 128, height: 128)
                .accessibilityHidden(true)

            Text("TimeSweep")
                .font(.system(size: 24, weight: .bold))

            Text(versionLabel)
                .foregroundStyle(.secondary)

            VStack(spacing: 8) {
                Text(bundle.object(forInfoDictionaryKey: "NSHumanReadableCopyright") as? String ?? "")
                    .multilineTextAlignment(.center)
                HStack(spacing: 4) {
                    Text("Based on")
                    Link("TimeMachineTrimmer", destination: URL(string:
                        "https://github.com/ricardoleal/TimeMachineTrimmer")!)
                    Text("by Ricardo Leal")
                        .fixedSize()
                }
                .fixedSize()
            }
        }
        .font(.system(size: 13))
        .padding(32)
        .frame(width: 480, height: 400)
    }

    private var versionLabel: String {
        let version = bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
        let build = bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
        return "Version \(version) (\(build))"
    }
}

private struct SettingsWindowCommands: Commands {
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button("Settings\u{2026}") {
                openWindow(id: "settings")
            }
            .keyboardShortcut(",", modifiers: .command)
        }
    }
}
