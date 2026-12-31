import CoreGraphics
import DeliaCore
import Foundation
import Observation

/// Measurements in transcript order. Usually the rows are also disjoint in y, so a scroll can
/// find its first visible row by binary search. During layout an old, taller measurement can
/// overlap any number of rows. Track each broken adjacency until the measurements agree again.
private struct RowIndex {
    typealias Row = (offset: Int, frame: CGRect)
    private(set) var rows: [Row] = []
    private var overlaps: Set<Int> = []
    var ordered: Bool { overlaps.isEmpty }

    func first(where matches: (Row) -> Bool) -> Int {
        var low = 0, high = rows.count
        while low < high {
            let mid = low + (high - low) / 2
            if matches(rows[mid]) { high = mid } else { low = mid + 1 }
        }
        return low
    }

    mutating func rebuild(_ frames: [String: CGRect], positions: [String: Int]) {
        rows = frames.compactMap { id, frame in positions[id].map { (offset: $0, frame: frame) } }
            .sorted { $0.offset < $1.offset }
        overlaps.removeAll()
        for i in rows.indices { check(i) }
    }

    mutating func record(_ frame: CGRect, at offset: Int) {
        let i = first { $0.offset >= offset }
        if i < rows.count && rows[i].offset == offset { rows[i].frame = frame }
        else { rows.insert((offset, frame), at: i) }
        check(i)
        if i + 1 < rows.count { check(i + 1) }
    }

    private mutating func check(_ i: Int) {
        if i > 0 && rows[i - 1].frame.maxY > rows[i].frame.minY { overlaps.insert(rows[i].offset) }
        else { overlaps.remove(rows[i].offset) }
    }
}

/// Where the reader is in the transcript, from measured geometry in the content's own coordinate space: the first
/// line intersecting the viewport, its time and its pixel offset from the top, and whether the view is at the bottom
/// (recording R34). The anchor is kept per note, so leaving and returning, or moving the transcript inline, restores it.
@MainActor @Observable final class TranscriptViewport {
    private(set) var noteID: String?
    private(set) var frames: [String: CGRect] = [:]
    @ObservationIgnored private var index = RowIndex()
    /// Note R26: the frame of each marked line's words, for a find's match to be placed in them; not observed.
    @ObservationIgnored private(set) var wordsFrames: [String: CGRect] = [:]
    private(set) var visible = CGRect.zero
    /// Where the last scroll stopped, until a geometry pass says where the view is. Only that pass ends a restore, as a scroll run
    /// before the view knows its bars can be off by them.
    @ObservationIgnored private var scrolledTo: CGFloat?
    /// `visible`, after a scroll that no geometry pass has reported yet too, for a find's match placed in between (note R26).
    var visibleNow: CGRect { CGRect(x: visible.minX, y: scrolledTo ?? visible.minY, width: visible.width, height: visible.height) }
    private(set) var contentHeight: CGFloat = 0
    private(set) var atBottom = true
    /// A live line or a taller measured row can move the bottom before the requested scroll reaches it.
    /// Only the reader leaving the end should interrupt following or bring back Jump to live.
    var followsLive: Bool { requestedBottom || atBottom }
    private(set) var firstVisibleID: String?
    private(set) var anchors: [String: ViewportAnchor] = [:]
    private var times: [String: Int64] = [:]
    /// The anchor still to restore once the rows it needs have reported their frames.
    private(set) var pending: FollowAction?
    /// What the view should scroll to, handed to `scroll` as it is set: a y (an estimate for a row that has no frame
    /// yet, then the exact one once it measured), or the bottom edge. `requestedY` stays until `applied(at:)`, and
    /// `requestedBottom` until the reader scrolls up.
    var requestedY: CGFloat? { didSet { if let requestedY { scroll(requestedY) } } }
    @ObservationIgnored private var followOrigin = CGRect.zero
    var requestedBottom = false {
        didSet {
            if requestedBottom {
                if !oldValue { followOrigin = visible }
                scroll(.greatestFiniteMagnitude)
            }
        }
    }
    /// The shown view's scroller, told of every requested y as it is asked, the same one again included, so a scroll
    /// the view never made is asked for again and no view update has to carry it; the bottom is the greatest y.
    @ObservationIgnored var scroll: (CGFloat) -> Void = { _ in }
    /// The shown view's scroller lets the scrolls asked of it that have not run yet do nothing.
    @ObservationIgnored var dropScrolls: () -> Void = {}
    /// The current scroller. Two views can show this note while the inspector gives way to the inline transcript.
    @ObservationIgnored weak var owner: AnyObject?
    /// A restore or a late measurement changed the place the live follow reads.
    @ObservationIgnored var settled: () -> Void = {}
    private var awaitingLayout: String?
    /// Bumped by every anchor restore: the rows measure again even when their frame is unchanged, and a pending
    /// restore completes only from a frame measured in the current generation, never from a stale one.
    private(set) var restoreGeneration = 0
    /// Bumped by every open: the rows and the content measure again, as they may have reported before the open cleared
    /// their frames, or for another note.
    private(set) var openGeneration = 0
    private var measured: [String: Int] = [:]
    /// The layout the rows are measured in, moved on by whatever can move a row: an open, Hide filler words (`relaidOut`), a
    /// change laid out in place (`relaidInPlace`), a new width; a line added or changed takes itself and every line after it out
    /// of it (`lines`). A row's frame counts as a restore's measurement at once only in the layout it was measured in.
    private var layout = 0
    private var laidOutIn: [String: Int] = [:]
    /// The lines' words, in order, to find the first line a change of the lines reaches.
    private var words: [String] = []
    private var order: [String] = []
    private var positions: [String: Int] = [:]
    var anchor: ViewportAnchor? { noteID.flatMap { anchors[$0] } }

    func open(_ id: String, lines: [NoteLine]) {
        // Whatever was being restored belongs to the note being left; only the destination's restore is installed.
        dropScrolls()
        pending = nil; awaitingLayout = nil
        // A new window, a resized one or the inline slot lays rows out again: every old frame and the old view's
        // position are stale, so a restore never takes the old window's position for the new one's.
        clearMeasurements(); wordsFrames = [:]; requestedY = nil; requestedBottom = false; openGeneration += 1; visible = .zero; scrolledTo = nil
        layout += 1
        if noteID != id { contentHeight = 0; atBottom = anchors[id] == nil; firstVisibleID = nil; noteID = id }
        self.lines(lines)
        // Returning to a note: restore its kept anchor once the rows exist.
        if let kept = anchors[id] { restore(followAction(wasAtBottom: false, anchor: kept, lines: lines), lines: lines) }
    }
    /// Note `id` opens with `line` at the top of the transcript, as if the reader had left it there (summary R22).
    func keep(_ id: String, at line: NoteLine) { anchors[id] = ViewportAnchor(timeMs: line.startMs, offset: 0) }
    /// The window is closing: the geometry its views still report while they are torn down is not the reader's place,
    /// so nothing is kept from it until the next open. The kept anchors stay.
    func close() {
        dropScrolls(); owner = nil
        noteID = nil; pending = nil; awaitingLayout = nil; requestedY = nil; requestedBottom = false
        scroll = { _ in }; dropScrolls = {}; settled = {} // the window's view is going; the next one shown wires its own
    }
    /// Note R26: the restore under way is over, as a find's match already in view supersedes it: nothing more is asked for it,
    /// a scroll it asked that has not run yet does nothing, and the place the view is at is kept and published, as at a completion.
    func cancel() { pending = nil; awaitingLayout = nil; requestedY = nil; dropScrolls(); keepPlace(visible); settled() }
    /// Lines came or went throughout the transcript, as filler words shown or hidden (fillers R2): every frame may be from the
    /// layout before, so they are dropped, and the open generation makes every row drawn measure again, also rows whose frame
    /// did not change and a restore to the bottom, which bumps no restore generation. Called as the switch is saved, before the
    /// new layout measures, so every frame after it is the new layout's.
    func relaidOut() { clearMeasurements(); wordsFrames = [:]; openGeneration += 1; layout += 1 }
    private func clearMeasurements() {
        frames = [:]; measured = [:]; laidOutIn = [:]; index = RowIndex(); firstVisibleID = nil
    }
    /// A row changes in place, as an edit opens, closes or saves, or a speaker's name changes: rows may move, so no frame measured
    /// before counts as this layout's.
    func relaidInPlace() { layout += 1 }
    /// New lines: stale frames of ids that are gone are pruned, so a replaced live id never anchors a restore.
    func lines(_ lines: [NoteLine]) {
        // The first line whose id or words changed, as a live line added or Transcribe Again's: it and every line after it may move.
        let changed = zip(order.indices, lines).first { order[$0] != $1.id || words[$0] != $1.text }?.0 ?? min(order.count, lines.count)
        let rebuild = changed < order.count
        times = Dictionary(lines.map { ($0.id, $0.startMs) }, uniquingKeysWith: { a, _ in a })
        order = lines.map(\.id); words = lines.map(\.text)
        positions = Dictionary(order.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        laidOutIn = laidOutIn.filter { (positions[$0.key] ?? .max) < changed }
        frames = frames.filter { times[$0.key] != nil }; measured = measured.filter { times[$0.key] != nil }
        wordsFrames = wordsFrames.filter { times[$0.key] != nil }
        if rebuild {
            index.rebuild(frames, positions: positions)
            firstVisibleID = topRow(visible)?.key
        }
    }
    /// Note R26: a marked line's words were laid out at `frame`.
    func wordsFrame(_ id: String, _ frame: CGRect) { if times[id] != nil { wordsFrames[id] = frame } }
    func rowFrame(_ id: String, _ frame: CGRect) {
        guard let at = positions[id] else { return }
        if let last = frames[id], abs(last.width - frame.width) > 0.5 { layout += 1 } // a new width lays every row out again
        frames[id] = frame; measured[id] = restoreGeneration; laidOutIn[id] = layout
        index.record(frame, at: at)
        // Rows lie in order, never overlapping: a frame from before this restore out of order with this one is stale, as the
        // lazy stack lays out again by estimate the rows it does not show, so it is dropped, and a restore never waits for a
        // row, or estimates from one, where it no longer is.
        if !index.ordered && restoreGeneration > 0 {
            let count = frames.count
            for (other, last) in frames where measured[other] != restoreGeneration {
                guard let index = positions[other], index != at else { continue }
                if index < at ? last.maxY > frame.minY : last.minY < frame.maxY { frames[other] = nil }
            }
            if frames.count != count { index.rebuild(frames, positions: positions) }
        }
        // The reader's row follows the rows' newest measurements, also with no scroll, as after `relaidOut`.
        let first = topRow(visible), previous = firstVisibleID, followed = followsLive
        firstVisibleID = first?.key
        // The last line can measure after the final scroll geometry, without another change of the clip.
        if id == order.last, visible.height > 0 { updateBottom() }
        if visible.height > 0, pending == nil {
            let moved = (first?.key != previous || id == first?.key) && keep(first, in: visible)
            if moved || followed != followsLive { settled() }
        }
        if case .anchor(let anchored, let offset)? = pending, anchored == id { reach(frame, offset) } else { reviseEstimate() }
    }
    /// The anchored row measured for this restore: the exact position, from its newest measurement, as the lazy stack can
    /// report a row first where it only passes through. `pending` stays until the view's scroll geometry reached it (`applied`)
    /// or already matches (`viewport`). Already there (the row re-measured in place, or the last known y was right), or as near
    /// as the content allows, it completes without a scroll, as a scroll the view cannot make brings no geometry pass.
    private func reach(_ frame: CGRect, _ offset: Double) {
        awaitingLayout = nil
        let y = anchorY(frame, offset)
        if shows(y, visible) { complete(at: y) } else { requestedY = y }
    }
    /// While a restore waits for a row that has no frame, every new measurement and content height revises its
    /// estimate, so the view keeps moving towards the row until the lazy stack creates it and it reports its exact y. The same
    /// estimate is asked again when the view came to `seen` instead, as the lazy stack lays out its content again while it scrolls.
    /// Where no row is drawn, as past the last line's end while the content's height is still the stack's own estimate, nothing
    /// would ever measure: the view goes half way back to the end of the nearest measured row above.
    private func reviseEstimate(seen: CGFloat? = nil) {
        guard let id = awaitingLayout, frames[id] == nil, pending != nil else { return }
        var y = estimatedY(id)
        if let seen, topRow(visible) == nil, let end = frames.values.map(\.maxY).filter({ $0 <= seen }).max() { y = (end + seen) / 2 }
        let asked = requestedY.map { abs($0 - y) <= 1 } ?? false, there = seen.map { abs($0 - y) <= 1 } ?? true
        if !asked || !there { requestedY = y }
    }
    /// The view's scroll geometry arrived at `y`: the restore is complete when that is the requested y and the row's own
    /// measurement has come. Arriving at an estimate changes nothing, also when the row measured in that same layout
    /// and asked for its exact y meanwhile.
    func applied(at y: CGFloat) {
        guard awaitingLayout == nil, let requested = requestedY, abs(requested - y) <= 1 else { return }
        pending = nil; requestedY = nil
    }
    /// Where a row with no frame probably is: between two measured rows, its share of the space between the nearest one on
    /// each side, as the lazy stack's own estimates for rows it has not laid out can be far from the pitch elsewhere; past
    /// them, the nearest measured row's top moved by the index distance times the measured pitch (top to top, spacing
    /// included, between the measured rows farthest apart; one row's height when only one measured), and never inside a
    /// measured row above it far taller than that, where nothing new would measure; with nothing measured,
    /// its share of the content height. The scroll there creates the rows around it, which revise the estimate, and the
    /// row's own measurement then gives the exact y.
    func estimatedY(_ id: String) -> CGFloat {
        guard let at = positions[id] else { return 0 }
        if let frame = frames[id] { return max(0, frame.minY) }
        let known = index.rows
        guard let first = known.first, let last = known.last else {
            return order.isEmpty ? 0 : CGFloat(at) / CGFloat(order.count) * contentHeight
        }
        if at > first.offset, at < last.offset {
            let i = index.first { $0.offset > at }
            let above = known[i - 1], below = known[i]
            let rows = CGFloat(below.offset - above.offset), next = above.frame.minY + max(above.frame.height, (below.frame.minY - above.frame.minY) / rows)
            return next + (below.frame.minY - next) * CGFloat(at - above.offset - 1) / (rows - 1)
        }
        let pitch = last.offset > first.offset ? (last.frame.minY - first.frame.minY) / CGFloat(last.offset - first.offset) : first.frame.height
        if at > last.offset { return last.frame.minY + max(last.frame.height, pitch) + CGFloat(at - last.offset - 1) * pitch }
        return max(0, first.frame.minY + CGFloat(at - first.offset) * pitch)
    }
    func viewport(_ rect: CGRect, contentHeight: CGFloat) {
        // Following the bottom lasts until the reader scrolls up: content that grows below, as a long transcript's
        // rows replace their estimated heights or a line lands, is followed too.
        // When Jump to live disappears the clip grows up from the same bottom. Only moving both edges up
        // away from the end is a reader leaving it. Count small steps from the furthest point reached.
        if requestedBottom {
            if rect.minY < followOrigin.minY - 1, rect.maxY < followOrigin.maxY - 1, rect.maxY + 4 < contentHeight {
                requestedBottom = false
                dropScrolls()
            } else if rect.maxY >= followOrigin.maxY || rect.size != visible.size || contentHeight < self.contentHeight {
                followOrigin = rect
            }
        }
        // Old frames can overlap this column's first row even though the lazy stack never draws them again.
        if visible.width > 0, abs(rect.width - visible.width) > 0.5 { relaidOut() }
        if rect != visible { scrolledTo = nil }
        // The content's newest measurement; only before it has one, the lowest row measured stands in.
        visible = rect; self.contentHeight = contentHeight > 0 ? contentHeight : frames.values.map(\.maxY).max() ?? 0
        updateBottom()
        reviseEstimate(seen: rect.minY)
        let first = topRow(rect)
        firstVisibleID = first?.key
        // A pending restore completes from a geometry pass only with the row's frame of this generation, never a stale
        // one: no scroll when the position already matches (or the view is at its end or start and cannot go further), else
        // the exact y. An unchanged row (a live line appended below the reader) still re-measures, so it never stays pending.
        if case .anchor(let id, let offset)? = pending, let frame = frames[id], measured[id] == restoreGeneration {
            let y = anchorY(frame, offset)
            if shows(y, rect) { complete(at: y) } else { requestedY = y }
        }
        // The saved anchor stays until a restoration has completed.
        if pending == nil { keep(first, in: rect) }
    }
    /// The scroll view may stop a few points before a lazy stack's measured end even with its last line fully visible.
    private func updateBottom() {
        let end = visible.maxY + 4
        atBottom = contentHeight <= end || order.last.flatMap { frames[$0] }.map { $0.maxY <= end } == true
        if requestedBottom && !atBottom { scroll(.greatestFiniteMagnitude) }
    }
    /// The shown view's scroller ran the scroll asked for `asked`, after the layout that asked it, and the scroll view stopped at
    /// `y`: short of `asked`, as at the content's end or its start, the view is as near as the scroll view reaches, and a restore
    /// whose row measured ends there, also when the view did not move and no geometry pass follows.
    func landed(asked: CGFloat, at y: CGFloat) {
        scrolledTo = y
        guard pending != nil, awaitingLayout == nil, let requested = requestedY, abs(requested - asked) <= 1, abs(y - asked) > 1 else { return }
        // The view is where the scroll view stopped before a geometry pass says so: that place, not the one before, is the
        // view's, kept and published; the pass that reports it later changes nothing.
        pending = nil; awaitingLayout = nil; requestedY = nil
        viewport(CGRect(origin: CGPoint(x: visible.minX, y: y), size: visible.size), contentHeight: contentHeight)
        settled()
    }
    /// The reader's place, kept per note: the row at the top edge, its time and the view's offset into it.
    private func keepPlace(_ rect: CGRect) { keep(topRow(rect), in: rect) }
    @discardableResult private func keep(_ first: (key: String, value: CGRect)?, in rect: CGRect) -> Bool {
        guard let first, let id = noteID else { return false }
        let anchor = ViewportAnchor(timeMs: times[first.key] ?? 0, offset: Double(rect.minY - first.value.minY))
        guard anchors[id] != anchor else { return false }
        anchors[id] = anchor
        return true
    }
    /// The restore is complete with the view where it should be: a different y asked meanwhile, as an estimate, may still be on
    /// its way to the view, so `y` is asked last and that scroll never ends the view. The reader's place is kept from there and
    /// published, also when no geometry pass follows, as when the row measures with the view already there.
    private func complete(at y: CGFloat) {
        if let asked = requestedY, abs(asked - y) > 1 { scroll(y) }
        pending = nil; awaitingLayout = nil; requestedY = nil
        keepPlace(visible); settled()
    }
    /// The anchor's place in its row's frame: its offset into the row. For every restore, an offset the row is no longer as tall
    /// as, as a line that got shorter for any reason (its filler words hidden, fillers R2, its words edited, a wider window),
    /// keeps the reader on that row with its end in view, never on a later row: a row shorter than the view shows whole from
    /// its top.
    private func anchorY(_ frame: CGRect, _ offset: Double) -> CGFloat {
        frame.minY + (CGFloat(offset) < frame.height ? CGFloat(offset) : max(0, min(frame.height - 1, frame.height - visible.height)))
    }
    /// The view at `rect` shows `y`: at it, or at its start with `y` above it, as a find's match in the first lines brought to the
    /// middle (note R26). Whether a `y` below the last place the view can take is reached is the scroll view's to say (`landed`),
    /// never a content height or a last row's frame, which can be a layout behind.
    private func shows(_ y: CGFloat, _ rect: CGRect) -> Bool {
        abs(rect.minY - y) <= 1 || (y < rect.minY && rect.minY <= 1)
    }
    /// The row at the top edge: the lowest top at or above it, so a row still holding a taller measurement from a narrower
    /// layout never takes the edge from the row really there; else the first row below the edge.
    private func topRow(_ rect: CGRect) -> (key: String, value: CGRect)? {
        if index.ordered {
            let i = index.first { $0.frame.maxY > rect.minY }
            guard i < index.rows.count else { return nil }
            let row = index.rows[i]
            return row.frame.minY < rect.maxY ? (order[row.offset], row.frame) : nil
        }
        var above: (key: String, value: CGRect)?, below: (key: String, value: CGRect)?
        for row in frames where row.value.maxY > rect.minY && row.value.minY < rect.maxY {
            if row.value.minY <= rect.minY {
                if row.value.minY > (above?.value.minY ?? -.infinity) { above = row }
            } else if row.value.minY < (below?.value.minY ?? .infinity) { below = row }
        }
        return above ?? below
    }
    /// After a model update: bottom follows at once; an anchor waits for its row's frame of this generation. `relaid`: the
    /// restore of Hide filler words' new layout (`relaidOut`), whose frames of rows not holding the view it drops.
    func restore(_ action: FollowAction, lines: [NoteLine], relaid: Bool = false) {
        self.lines(lines)
        switch action {
        case .bottom: pending = nil; awaitingLayout = nil; requestedY = nil; requestedBottom = true
        case .anchor(let id, let offset):
            requestedBottom = false
            // The generation makes every row measure again, so an unchanged frame also reports and finishes the
            // restore without moving the view; a row with no frame is reached by its estimated y first.
            pending = action; awaitingLayout = id; restoreGeneration += 1
            if let frame = frames[id], laidOutIn[id] == layout, visible.height > 0, frame.minY <= visible.minY, frame.maxY >= visible.maxY {
                // A row holding the whole view, as a line far taller than it, is the only row the lazy stack draws there, and
                // after a new layout none measures again until the view moves: its frame of this layout is this restore's
                // measurement, as for every restore until the layout moves on, and a newer one, if it comes, is too.
                measured[id] = restoreGeneration; reach(frame, offset)
            } else if relaid {
                // Any other frame of the new layout can be where a row only passes through: they are dropped, and the restore
                // goes by estimate until the rows measure for it.
                clearMeasurements(); requestedY = estimatedY(id)
            } else if let frame = frames[id] {
                // A created row re-measures where it is; a row the lazy stack released is reached by its last known y.
                if !frame.intersects(visible) { requestedY = anchorY(frame, offset) }
            } else { requestedY = estimatedY(id) }
        case .none: pending = nil; awaitingLayout = nil
        }
    }
}

/// A restore anchored on a line the transcript does not show, as one of filler words alone (fillers R2), moves to the
/// nearest line it shows: the next one in the transcript, else the one before, at its top. A line in neither is none.
func shownFollow(_ action: FollowAction, shown: [NoteLine], all: [NoteLine]) -> FollowAction {
    guard case .anchor(let id, _) = action, !shown.contains(where: { $0.id == id }) else { return action }
    guard let at = all.firstIndex(where: { $0.id == id }) else { return .none }
    let ids = Set(shown.map(\.id))
    let line = all[(at + 1)...].first { ids.contains($0.id) } ?? all[..<at].last { ids.contains($0.id) }
    return line.map { .anchor(lineID: $0.id, offset: 0) } ?? .none
}

/// The part of the transcript's visible rect the reader sees: below the bars over its top, as Speaker insights' (insights
/// R2), so the reader's place is a line they can see, saved and restored in the same space.
func unobscured(_ visible: CGRect, top: CGFloat) -> CGRect {
    CGRect(x: visible.minX, y: visible.minY + top, width: visible.width, height: max(0, visible.height - top))
}
