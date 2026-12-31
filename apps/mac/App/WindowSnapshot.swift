// Delia's own accessibility tree and window image for the UI check (docs/platforms/mac.md, The UI check): read and
// rendered in-process, so no other program needs Accessibility or Screen Recording access, and no input is sent.

import AppKit
import ApplicationServices
import Foundation

/// One node of a window's accessibility tree: its role, its label (or title), its value and its identifier.
struct AccessibilityNode: Equatable {
    let depth: Int
    let role: String
    let label: String
    let value: String
    var identifier = ""
    var line: String { String(repeating: "  ", count: depth) + role + " \"" + label + "\"" + (value.isEmpty ? "" : " = " + value) }
}

/// SwiftUI builds its accessibility nodes only once an assistive client has asked the app for them. This asks Delia
/// itself, through the public client API on its own process, which needs no Accessibility permission.
@MainActor func askOwnAccessibility() {
    var windows: CFTypeRef?
    _ = AXUIElementCopyAttributeValue(AXUIElementCreateApplication(getpid()), kAXWindowsAttribute as CFString, &windows)
}

/// SwiftUI's accessibility nodes answer the NSAccessibility selectors but do not adopt the Swift protocol, so the walk
/// goes through the selectors; a list's rows and columns answer only the older attribute call.
@MainActor private func attribute(_ node: NSObject, _ name: String) -> Any? {
    let selector = NSSelectorFromString(name)
    if node.responds(to: selector) { return node.perform(selector)?.takeUnretainedValue() }
    let legacy = NSSelectorFromString("accessibilityAttributeValue:")
    let names = ["accessibilityRole": "AXRole", "accessibilityLabel": "AXDescription", "accessibilityTitle": "AXTitle",
                 "accessibilityValue": "AXValue", "accessibilityChildren": "AXChildren", "accessibilityIdentifier": "AXIdentifier"]
    guard let old = names[name], node.responds(to: legacy) else { return nil }
    return node.perform(legacy, with: old)?.takeUnretainedValue()
}

/// The window's accessibility nodes in depth-first order; `stop` ends the walk early once it returns true, and the walk
/// does not go into a node `descend` refuses. The scale check needs the newest and oldest rows of Notes,
/// without asking AppKit to materialize thousands of intermediate rows.
@MainActor func accessibilityNodes(_ window: NSWindow, descend: (AccessibilityNode) -> Bool = { _ in true },
                                   outlineEnds: Int? = nil,
                                   stop: (AccessibilityNode, NSObject) -> Bool = { _, _ in false }) -> [AccessibilityNode] {
    var nodes: [AccessibilityNode] = [], done = false
    func walk(_ element: Any, depth: Int) {
        guard !done, let node = element as? NSObject, depth < 40 else { return }
        // A form's control can be titled by a text beside it, which VoiceOver reads as its label.
        let titled = (attribute(node, "accessibilityTitleUIElement") as? NSObject).flatMap { attribute($0, "accessibilityValue") as? String }
        let title = attribute(node, "accessibilityTitle") // a menu's is an attributed string
        let label = [attribute(node, "accessibilityLabel") as? String, title as? String ?? (title as? NSAttributedString)?.string, titled]
            .compactMap { $0 }.first { !$0.isEmpty } ?? ""
        let value = attribute(node, "accessibilityValue").map { String(describing: $0) } ?? ""
        let found = AccessibilityNode(depth: depth, role: attribute(node, "accessibilityRole") as? String ?? "?", label: label, value: value,
                                      identifier: attribute(node, "accessibilityIdentifier") as? String ?? "")
        nodes.append(found)
        if stop(found, node) { done = true; return }
        guard descend(found) else { return }
        let children = attribute(node, "accessibilityChildren") as? [Any] ?? []
        if found.role == "AXOutline" || found.role == "AXTable", let take = outlineEnds, children.count > 2 * take {
            for child in children.prefix(take) { walk(child, depth: depth + 1) }
            for child in children.suffix(take) { walk(child, depth: depth + 1) }
        } else {
            for child in children { if done { break }; walk(child, depth: depth + 1) }
        }
    }
    walk(window, depth: 0)
    return nodes
}

/// `role "label" = value` lines, indented by depth.
@MainActor func accessibilityTree(_ window: NSWindow, descend: (AccessibilityNode) -> Bool = { _ in true }, outlineEnds: Int? = nil) -> String {
    accessibilityNodes(window, descend: descend, outlineEnds: outlineEnds).map(\.line).joined(separator: "\n") + "\n"
}

/// Presses the first element labelled `label`, after the first node labelled or reading `after` when one is given, through
/// its own accessibility action, as VoiceOver would; false when there is none. No event is posted.
@MainActor func pressAccessibilityElement(_ window: NSWindow, label: String, after: String? = nil, identifier: String? = nil) -> Bool {
    guard let target = accessibilityElement(window, label: label, after: after, identifier: identifier, where: { $0.responds(to: NSSelectorFromString("accessibilityPerformPress")) }) else {
        return false
    }
    _ = target.perform(NSSelectorFromString("accessibilityPerformPress")) // it returns a BOOL, never an object to read
    return true
}
/// Scrolls the window's largest scroll view so the first element labelled `label` shows, as a reader scrolls to it, for a
/// picture; false when there is none. No event is posted.
@MainActor func scrollToAccessibilityElement(_ window: NSWindow, label: String) -> Bool {
    func scrolls(_ view: NSView) -> [NSScrollView] { ((view as? NSScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls) }
    guard let element = accessibilityElement(window, label: label, after: nil) as? NSAccessibilityElementProtocol,
          let scroll = window.contentView.map(scrolls)?.max(by: { $0.frame.height < $1.frame.height }), let document = scroll.documentView
    else { return false }
    document.scrollToVisible(document.convert(window.convertFromScreen(element.accessibilityFrame()), from: nil))
    return true
}
/// The first element labelled `label` that `take` accepts, after the first node labelled or reading `after` when one is given.
@MainActor private func accessibilityElement(_ window: NSWindow, label: String, role: String? = nil, after: String?, identifier: String? = nil,
                                             where take: (NSObject) -> Bool = { _ in true }) -> NSObject? {
    var target: NSObject?, past = after == nil
    _ = accessibilityNodes(window, descend: { $0.role != "AXOutline" }, stop: { found, node in
        if !past { past = found.label == after || found.value == after; return false }
        guard found.label == label, role.map({ found.role == $0 }) ?? true,
              identifier.map({ found.identifier == $0 }) ?? true, take(node) else { return false }
        target = node; return true
    })
    return target
}

/// Types `text` into the text field labelled `label`, after the node labelled or reading `after` when one is given, as the
/// keyboard does: the field takes the cursor, and its own editor takes the text through its text input in place of what it
/// held. No event is posted. False when there is no such field.
@MainActor func typeIntoField(_ window: NSWindow, label: String, after: String? = nil, _ text: String) -> Bool {
    guard let cell = accessibilityElement(window, label: label, role: "AXTextField", after: after) else { return false }
    func fields(_ view: NSView) -> [NSTextField] { ((view as? NSTextField).map { [$0] } ?? []) + view.subviews.flatMap(fields) }
    // Another field's editing ends first, and only this field's own editor takes the text.
    guard let field = window.contentView.map(fields)?.first(where: { $0 === cell || $0.cell === cell }), window.makeFirstResponder(nil),
          window.makeFirstResponder(field), let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
          editor.delegate === field else { return false }
    editor.selectAll(nil); editor.insertText(text, replacementRange: NSRange(location: NSNotFound, length: 0))
    return true
}


/// Runs the action named `action` of the first element whose label, or value when it has none, is `label` or starts with
/// `label` and a comma, through the element's own accessibility action, as VoiceOver's Actions menu does; false when there
/// is none. No event is posted.
@MainActor func performAccessibilityAction(_ window: NSWindow, label: String, action: String) -> Bool {
    var target: NSAccessibilityCustomAction?
    _ = accessibilityNodes(window, stop: { found, node in
        let text = found.label.isEmpty ? found.value : found.label
        guard text == label || text.hasPrefix(label + ","),
              let actions = attribute(node, "accessibilityCustomActions") as? [NSAccessibilityCustomAction] else { return false }
        target = actions.first { $0.name == action }
        return target != nil
    })
    guard let target else { return false }
    if let handler = target.handler { return handler() }
    guard let receiver = target.target as? NSObject, let selector = target.selector else { return false }
    _ = receiver.perform(selector, with: target)
    return true
}

/// The window's content rendered by its own views into PNG bytes.
@MainActor func windowImage(_ window: NSWindow) throws -> Data {
    guard let view = window.contentView, let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { throw CocoaError(.featureUnsupported) }
    view.cacheDisplay(in: view.bounds, to: rep)
    guard let png = rep.representation(using: .png, properties: [:]) else { throw CocoaError(.featureUnsupported) }
    return png
}
