// The notch island's window (Mac design 6): a borderless, non-activating panel that never becomes key, on every
// Space and over full-screen apps, with its own tracking area so hovering works without the panel being key.

import AppKit
import SwiftUI

final class IslandPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .statusBar
        hidesOnDeactivate = false
        canHide = false // Delia hides as its window closes; the island stays
        collectionBehavior = [.canJoinAllSpaces, .canJoinAllApplications, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isOpaque = false; backgroundColor = .clear; hasShadow = false
        isReleasedWhenClosed = false
        isMovableByWindowBackground = false
        ignoresMouseEvents = false
        acceptsMouseMovedEvents = true
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The SwiftUI island. The panel is never key, so every click is a first click: it acts instead of activating.
final class IslandHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Hosts the SwiftUI island and reports the pointer entering and leaving, whichever window is key.
final class IslandHostView: NSView {
    var hoverChanged: (Bool) -> Void = { _ in }
    private var tracking: NSTrackingArea?
    init(_ content: NSView) {
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([content.leadingAnchor.constraint(equalTo: leadingAnchor), content.trailingAnchor.constraint(equalTo: trailingAnchor),
                                     content.topAnchor.constraint(equalTo: topAnchor), content.bottomAnchor.constraint(equalTo: bottomAnchor)])
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area); tracking = area
    }
    override func mouseEntered(with event: NSEvent) { hoverChanged(true) }
    override func mouseExited(with event: NSEvent) { hoverChanged(false) }
}

/// One screen's geometry, so placement is a pure function of plain values.
struct ScreenInfo: Equatable, Sendable {
    var id: UInt32
    var frame: CGRect
    /// The hardware notch in screen coordinates; nil without a notch.
    var notch: CGRect?
    var builtin: Bool
}

extension ScreenInfo {
    /// The notch is what the two auxiliary top areas leave between them. Only their widths and height are used, so the
    /// result does not depend on which origin they are reported in.
    @MainActor init?(_ screen: NSScreen) {
        guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
        let id = number.uint32Value, frame = screen.frame
        var notch: CGRect?
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea, left.height > 0,
           frame.width - left.width - right.width > 0 {
            notch = CGRect(x: frame.minX + left.width, y: frame.maxY - left.height, width: frame.width - left.width - right.width, height: left.height)
        }
        self.init(id: id, frame: frame, notch: notch, builtin: CGDisplayIsBuiltin(id) != 0)
    }
}

/// The screen under the pointer, else the built-in display, else the menu-bar display (Mac design 6).
func chooseScreen(pointer: CGPoint?, screens: [ScreenInfo]) -> ScreenInfo? {
    if let pointer, let under = screens.first(where: { $0.frame.contains(pointer) }) { return under }
    return screens.first(where: \.builtin) ?? screens.first
}

/// The island's frame: out of the notch sideways by `side` on each side, or a pill of the same width and
/// `pillHeight` hanging from the top centre of a screen without one (whatever the menu bar's inset is);
/// `cardHeight` grows it downward while the hover card is open, and at least `cardWidth` wide about the same centre.
/// Screens with a negative origin work the same.
func islandFrame(on screen: ScreenInfo, side: CGFloat, pillGap: CGFloat, pillHeight: CGFloat, cardHeight: CGFloat, cardWidth: CGFloat = 0) -> CGRect {
    let top: CGRect
    if let notch = screen.notch, notch.height > 0 {
        top = CGRect(x: notch.minX - side, y: notch.minY, width: notch.width + 2 * side, height: notch.height)
    } else {
        top = CGRect(x: screen.frame.midX - side - pillGap / 2, y: screen.frame.maxY - pillHeight, width: 2 * side + pillGap, height: pillHeight)
    }
    let width = cardHeight > 0 ? max(top.width, cardWidth) : top.width
    return CGRect(x: top.midX - width / 2, y: top.minY - cardHeight, width: width, height: top.height + cardHeight)
}

/// The resting island's hover zone (recording R42): the notch itself, or the pill's place on a screen without one.
func restZone(on screen: ScreenInfo, side: CGFloat, pillGap: CGFloat, pillHeight: CGFloat) -> CGRect {
    if let notch = screen.notch, notch.height > 0 { return notch }
    return islandFrame(on: screen, side: side, pillGap: pillGap, pillHeight: pillHeight, cardHeight: 0)
}
