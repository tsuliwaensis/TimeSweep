import SwiftUI

struct ContentView: View {
    @Environment(BackupViewModel.self) private var viewModel
    @State private var showTrimNowSheet = false
    @State private var hasFinishedLaunchScan = false

    var body: some View {
        ZStack {
            DashboardView(isReadyForInitialFocus: hasFinishedLaunchScan)
                .overlay {
                    if viewModel.state == .scanning {
                        Color.black.opacity(0.12)
                    }
                }
                .overlay {
                    if viewModel.state == .scanning {
                        VStack(spacing: 12) {
                            ProgressView()
                                .scaleEffect(1.2)
                            Text("Scanning backups...")
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        .padding(24)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10))
                        .shadow(color: .black.opacity(0.15), radius: 16)
                    }
                }
                .onAppear {
                    viewModel.loadDestinations()
                    viewModel.startStatusPolling()
                }

            Color.clear
                .sheet(isPresented: .constant(viewModel.state == .previewing)) {
                    PreviewSheet()
                        .interactiveDismissDisabled()
                }
            Color.clear
                .sheet(isPresented: .constant(viewModel.state == .deleting)) {
                    ProgressSheet()
                        .interactiveDismissDisabled()
                }
            if case .done = viewModel.state, !viewModel.isTrimNowActive {
                Color.clear
                    .sheet(isPresented: .constant(true)) {
                        ResultSheet()
                    }
            }
            if case .error(let message) = viewModel.state {
                Color.clear
                    .alert("Error", isPresented: .constant(true)) {
                        Button("OK") { viewModel.state = .ready }
                    } message: {
                        Text(message)
                    }
            }
        }
        .sheet(isPresented: Bindable(viewModel).needsPermissionSheet) {
            PermissionView()
        }
        .sheet(isPresented: $showTrimNowSheet) {
            TrimNowSheet()
                .environment(viewModel)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("openTrimNow"))) { _ in
            showTrimNowSheet = true
        }
        .task {
            await viewModel.scanBackupsOnLaunch()
            hasFinishedLaunchScan = true
        }
        .background(WindowSetup().allowsHitTesting(false))
        .tint(Color.accentTeal)
    }
}

struct WindowSetup: NSViewRepresentable {
    private static let closeDelegate = WindowCloseDelegate()
    static var mainWindow: NSWindow?

    static func showMainWindow() {
        guard let window = mainWindow else { return }
        NSApp.unhide(nil)
        if window.isMiniaturized {
            window.deminiaturize(nil)
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }

    func makeNSView(context: Context) -> NSView {
        WindowView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class WindowView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard let window, WindowSetup.mainWindow !== window else { return }
            window.titlebarAppearsTransparent = true
            window.isMovableByWindowBackground = true
            window.styleMask.insert(.fullSizeContentView)
            window.setContentSize(NSSize(width: 960, height: 520))
            window.minSize = NSSize(width: 760, height: 400)
            window.isReleasedWhenClosed = false
            window.delegate = WindowSetup.closeDelegate
            WindowSetup.mainWindow = window
            Task { @MainActor in
                WindowSetup.showMainWindow()
            }
        }
    }
}

private class WindowCloseDelegate: NSObject, NSWindowDelegate {
    func windowShouldClose(_ sender: NSWindow) -> Bool {
        sender.orderOut(nil)
        return false
    }
}
