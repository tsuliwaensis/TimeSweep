import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var menuObservers: [NSObjectProtocol] = []
    private var menuUpdateScheduled = false
    // AppKit puts its Help search field here so the visible Help menu contains only License.
    private let helpSearchMenu = NSMenu(title: "Help Search")

    func applicationWillFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.helpMenu = helpSearchMenu
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        installMenuPolicyObservers()
        scheduleMenuPrune()
        AutoTrimService.shared.start()
        WindowSetup.showMainWindow()

        checkHelperInstallOnLaunch()
    }

    private func installMenuPolicyObservers() {
        let center = NotificationCenter.default
        let notifications: [Notification.Name] = [
            NSWindow.didBecomeKeyNotification,
            NSWindow.didBecomeMainNotification,
            NSApplication.didBecomeActiveNotification,
            NSWindow.didEnterFullScreenNotification,
            NSWindow.didExitFullScreenNotification,
            NSMenu.didAddItemNotification
        ]
        menuObservers = notifications.map { name in
            center.addObserver(forName: name, object: nil, queue: .main) { [weak self] notification in
                if name == NSMenu.didAddItemNotification,
                   let menu = notification.object as? NSMenu,
                   menu !== NSApp.mainMenu {
                    return
                }
                self?.scheduleMenuPrune()
            }
        }
    }

    private func scheduleMenuPrune() {
        guard !menuUpdateScheduled else { return }
        menuUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.menuUpdateScheduled = false
            guard let menu = NSApp.mainMenu else { return }
            if NSApp.helpMenu !== self.helpSearchMenu {
                NSApp.helpMenu = self.helpSearchMenu
            }
            MainMenuPolicy.apply(to: menu, windowsMenu: NSApp.windowsMenu)
        }
    }

    private func checkHelperInstallOnLaunch() {
        let client = HelperClient()
        guard !client.isInstalled else { return }

        DispatchQueue.main.asyncAfter(deadline: .now() + 1) {
            let alert = NSAlert()
            alert.messageText = "Install Privileged Helper"
            alert.informativeText =
                "TimeSweep needs a privileged helper to delete backups. Install it now?"
            alert.addButton(withTitle: "Install")
            alert.addButton(withTitle: "Later")
            if alert.runModal() == .alertFirstButtonReturn {
                Task {
                    do {
                        try await client.ensureInstalled()
                        DebugLogger.log("helperInstallOnLaunch: installed successfully")
                    } catch {
                        DebugLogger.log("helperInstallOnLaunch: failed — \(error.localizedDescription)")
                    }
                }
            }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    func applicationShouldHandleReopen(
        _ sender: NSApplication,
        hasVisibleWindows flag: Bool
    ) -> Bool {
        WindowSetup.showMainWindow()
        return true
    }
}
