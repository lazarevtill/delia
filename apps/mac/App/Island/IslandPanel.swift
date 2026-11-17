// The notch island's window (Mac design 6): a borderless, non-activating panel that never becomes key, on every
// Space and over full-screen apps, with its own tracking area so hovering works without the panel being key. It is not
// opaque and leaves `ignoresMouseEvents` unset, so the window server sends its clear pixels' clicks to the window
// below: around the island's shape, which springs inside it (recording R42).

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
        acceptsMouseMovedEvents = true
    }
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// The SwiftUI island. The panel is never key, so every click is a first click: it acts instead of activating.
final class IslandHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Hosts the SwiftUI island and reports the pointer entering and leaving its shape, whichever window is key.
final class IslandHostView: NSView {
    var hoverChanged: (Bool) -> Void = { _ in }
    /// The island's shape in this view's coordinates, where the pointer counts as over it; none until it is placed.
    var hoverRect: NSRect? { didSet { if hoverRect != oldValue { updateTrackingAreas() } } }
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
        tracking = nil
        guard let rect = hoverRect else { return }
        // A pointer already inside the new shape is told when it leaves; one outside, when it enters.
        let inside = window.map { rect.contains(convert($0.mouseLocationOutsideOfEventStream, from: nil)) } ?? false
        let area = NSTrackingArea(rect: rect, options: inside ? [.mouseEnteredAndExited, .activeAlways, .assumeInside] : [.mouseEnteredAndExited, .activeAlways],
                                  owner: self, userInfo: nil)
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

/// What the island shows, each form with its own size (recording R40, R42).
enum IslandForm: Equatable, Sendable {
    /// At rest: the notch a little wider, with the mascot in it.
    case peek
    /// Recording or notes ready: wider, the mascot left of the notch and the time or "Notes ready" right of it.
    case compact
    /// Under the pointer: one panel with its card; a recording's is taller.
    case open, openRecording
}

/// The island's outline in screen coordinates: `rect` is its body, flush with the top of the screen; `ear` the radius of
/// the concave ears that join it to the screen's top edge while small, `top` that of its convex top corners when open,
/// and `bottom` that of its bottom corners.
struct IslandGeometry: Equatable, Sendable {
    var rect: CGRect
    var ear: CGFloat
    var top: CGFloat
    var bottom: CGFloat
}

/// The form of each state: hidden has none; under the pointer every other state opens.
func islandForm(_ phase: IslandController.Phase, open: Bool) -> IslandForm? {
    switch phase {
    case .hidden: nil
    case .rest: open ? .open : .peek
    case .recording: open ? .openRecording : .compact
    case .ready: open ? .open : .compact
    }
}

/// The island's top row: the notch, or on a screen without one a gap of `pillGapPoints`, `pillHeightPoints` high, at the
/// top centre, whatever the menu bar's height. Screens with a negative origin work the same.
func islandRow(on screen: ScreenInfo, sizes: IslandSizes) -> CGRect {
    if let notch = screen.notch, notch.height > 0 { return notch }
    return CGRect(x: screen.frame.midX - sizes.pillGapPoints / 2, y: screen.frame.maxY - sizes.pillHeightPoints,
                  width: sizes.pillGapPoints, height: sizes.pillHeightPoints)
}

/// The island's outline for `form`: out of the top row by a side on each side while small, at the row's height; open,
/// `openWidthPoints` wide, never narrower than compact, hanging from the top of the screen.
func islandGeometry(_ form: IslandForm, on screen: ScreenInfo, sizes: IslandSizes) -> IslandGeometry {
    let row = islandRow(on: screen, sizes: sizes)
    let compact = row.width + 2 * sizes.compactSidePoints, open = max(sizes.openWidthPoints, compact)
    let (width, height): (CGFloat, CGFloat) = switch form {
    case .peek: (row.width + 2 * sizes.peekSidePoints, row.height)
    case .compact: (compact, row.height)
    case .open: (open, max(sizes.openHeightPoints, row.height))
    case .openRecording: (open, max(sizes.recordingOpenHeightPoints, row.height))
    }
    let small = form == .peek || form == .compact
    return IslandGeometry(rect: CGRect(x: row.midX - width / 2, y: row.maxY - height, width: width, height: height),
                          ear: small ? sizes.earPoints : 0, top: small ? 0 : sizes.earPoints, bottom: small ? sizes.cornerPoints : sizes.openCornerPoints)
}

/// The panel for a state: its closed and open forms with their ears, so the island grows and shrinks inside it; none
/// while hidden.
func islandPanelFrame(_ phase: IslandController.Phase, on screen: ScreenInfo, sizes: IslandSizes) -> CGRect {
    [false, true].compactMap { islandForm(phase, open: $0) }.reduce(CGRect.null) { frame, form in
        let outline = islandGeometry(form, on: screen, sizes: sizes)
        return frame.union(outline.rect.insetBy(dx: -outline.ear, dy: 0))
    }
}
