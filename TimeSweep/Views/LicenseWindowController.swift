import AppKit

@MainActor
final class LicenseWindowController: NSWindowController {
    static let shared = LicenseWindowController()

    init(bundle: Bundle = .main) {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 430),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "License"
        window.identifier = NSUserInterfaceItemIdentifier("license")
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        // Include the native title bar in the requested 720 × 430 window size.
        window.setFrame(NSRect(x: 0, y: 0, width: 720, height: 430), display: false)

        let scrollView = NSScrollView(frame: window.contentLayoutRect)
        scrollView.autoresizingMask = [.width, .height]
        scrollView.hasVerticalScroller = true
        scrollView.borderType = .noBorder
        let textView = Self.makeTextView(bundle: bundle, frame: scrollView.contentView.bounds)
        scrollView.documentView = textView
        window.contentView = scrollView
        window.initialFirstResponder = textView
        window.center()
        super.init(window: window)
    }

    required init?(coder: NSCoder) {
        nil
    }

    private static func makeTextView(bundle: Bundle, frame: NSRect) -> NSTextView {
        let textView = NSTextView(frame: frame)

        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.font = .systemFont(ofSize: 13)
        textView.textColor = .textColor
        textView.backgroundColor = .textBackgroundColor
        textView.textContainerInset = NSSize(width: 20, height: 20)
        textView.isVerticallyResizable = true
        textView.isHorizontallyResizable = false
        textView.autoresizingMask = [.width]
        textView.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        textView.textContainer?.widthTracksTextView = true
        textView.textContainer?.containerSize = NSSize(
            width: frame.width - 40,
            height: .greatestFiniteMagnitude
        )
        textView.setAccessibilityLabel("License")
        if let url = bundle.url(forResource: "LICENSE", withExtension: nil),
           let license = try? String(contentsOf: url, encoding: .utf8) {
            textView.string = license
        } else {
            textView.string = "The LICENSE file could not be read from the app bundle."
        }
        return textView
    }

    func showLicense() {
        if window?.isMiniaturized == true {
            window?.deminiaturize(nil)
        }
        showWindow(nil)
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate()
    }
}
