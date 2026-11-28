import AppKit
import Foundation

@MainActor
func runNativeToolTipTests() {
    let container = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 100))
    let button = NSButton(frame: container.bounds)
    let tooltip = NativeToolTip.ToolTipView(text: "Debug Log")
    tooltip.frame = container.bounds
    container.addSubview(button)
    container.addSubview(tooltip)

    assertEqual(tooltip.toolTip, "Debug Log", "native tooltip preserves help text")
    assertFalse(tooltip.acceptsFirstResponder, "tooltip does not take keyboard focus")
    assertFalse(tooltip.isAccessibilityElement(), "tooltip does not add an accessibility element")
    assertNil(tooltip.hitTest(NSPoint(x: 20, y: 20)), "tooltip ignores pointer hit testing")
    assertTrue(
        container.hitTest(NSPoint(x: 20, y: 20)) === button,
        "pointer clicks reach the underlying control"
    )
    NativeToolTip.dismantleNSView(tooltip, coordinator: ())
    assertNil(tooltip.toolTip, "removing a tooltip clears AppKit tracking text")
}
