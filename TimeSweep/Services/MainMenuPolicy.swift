import AppKit

@MainActor
enum MainMenuPolicy {
    static func apply(to menu: NSMenu, windowsMenu: NSMenu?) {
        for item in menu.items.dropFirst() where shouldHide(item, windowsMenu: windowsMenu) {
            item.isHidden = true
        }
    }

    private static let viewSelectors: Set<Selector> = [
        #selector(NSWindow.toggleFullScreen(_:)),
        #selector(NSWindow.toggleToolbarShown(_:)),
        #selector(NSWindow.runToolbarCustomizationPalette(_:)),
        #selector(NSWindow.toggleTabBar(_:)),
        #selector(NSWindow.toggleTabOverview(_:)),
        #selector(NSSplitViewController.toggleSidebar(_:))
    ]

    private static let editSelectors: Set<Selector> = [
        NSSelectorFromString("undo:"),
        NSSelectorFromString("redo:"),
        #selector(NSText.cut(_:)),
        #selector(NSText.copy(_:)),
        #selector(NSText.paste(_:)),
        #selector(NSText.selectAll(_:))
    ]

    private static let protectedSelectors: Set<Selector> = [
        #selector(NSWindow.performClose(_:)),
        #selector(NSWindow.performMiniaturize(_:)),
        #selector(NSWindow.performZoom(_:)),
        #selector(NSApplication.arrangeInFront(_:))
    ]

    private static func shouldHide(_ item: NSMenuItem, windowsMenu: NSMenu?) -> Bool {
        guard let submenu = item.submenu else { return false }
        if submenu === windowsMenu || item.title == "Actions" {
            return false
        }
        if submenu.items.contains(where: { menuItem in
            guard let action = menuItem.action else { return false }
            return protectedSelectors.contains(action)
        }) {
            return false
        }
        let identifier = submenu.identifier?.rawValue.lowercased() ?? ""
        if identifier.contains("edit") || identifier.contains("view") {
            return true
        }
        if submenu.items.contains(where: { menuItem in
            guard let action = menuItem.action else { return false }
            return viewSelectors.contains(action) || editSelectors.contains(action)
        }) {
            return true
        }
        return item.title == "View" || item.title == "Edit"
    }
}
