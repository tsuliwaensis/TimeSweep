import AppKit

MainActor.assumeIsolated {
    let application = NSApplication.shared
    let delegate = NotificationAppDelegate()
    application.delegate = delegate
    application.run()
}
