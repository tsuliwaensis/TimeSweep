import SwiftUI

struct NativeToolTip: NSViewRepresentable {
    let text: String

    func makeNSView(context: Context) -> ToolTipView {
        ToolTipView(text: text)
    }

    func updateNSView(_ nsView: ToolTipView, context: Context) {
        nsView.toolTip = text
    }

    static func dismantleNSView(_ nsView: ToolTipView, coordinator: ()) {
        nsView.toolTip = nil
    }

    final class ToolTipView: NSView {
        init(text: String) {
            super.init(frame: .zero)
            toolTip = text
            setAccessibilityElement(false)
        }

        required init?(coder: NSCoder) {
            return nil
        }

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }
    }
}

extension View {
    func nativeToolTip(_ text: String) -> some View {
        background(NativeToolTip(text: text).allowsHitTesting(false))
            .accessibilityHint(text)
    }
}
