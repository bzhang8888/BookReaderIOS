import SwiftUI
import UIKit
import Observation

/// The scroll-mode pixel offset, held in an `@Observable` object instead of `@State` on
/// `ReaderView`. With Observation only views whose `body` actually *reads* `offset` are
/// invalidated when it changes -- that's `ScrollPageStack` alone. Before, `dragOffset` was plain
/// `@State` on the 2,500-line `ReaderView`, so every drag frame re-ran its entire `body`, rebuilding
/// all three pages' text, which is the classic SwiftUI drag-jank pattern (worst on 120 Hz screens).
/// Now `ReaderView`'s body only re-runs when a page boundary is actually crossed.
@Observable
final class ScrollOffsetState {
    var offset: CGFloat = 0
    /// Measured on-screen height of each rendered slot, keyed by `ScrollSlot.key`. Real usage
    /// feedback: every page used to occupy exactly one screen height, so the unused space at the
    /// bottom of each page (a page rarely ends exactly on the last pixel) showed up as a visible
    /// gap between page 1 and page 2 while scrolling. Slots are now stacked by their real rendered
    /// height, so consecutive pages join with ordinary line/paragraph spacing.
    var heights: [String: CGFloat] = [:]
}

/// One page (or the book-info page before chapter 1) in the scroll-mode stack.
struct ScrollSlot: Identifiable {
    /// Position relative to the current page: 0 = current, -1 = previous, +1 = next ...
    let relative: Int
    /// Stable identity of the content (chapter + character range), so a measured height is
    /// reused only for exactly the same text.
    let key: String
    let view: AnyView
    var id: Int { relative }
}

/// Positions the pre-built page slots by the live offset. The slot views are built by
/// `ReaderView` (when the current page changes) and passed in as values; per-frame work here is
/// just one `.offset` change per slot.
struct ScrollPageStack: View {
    let state: ScrollOffsetState
    /// Used for a slot that hasn't been measured yet (its first frame on screen).
    let fallbackHeight: CGFloat
    let slots: [ScrollSlot]

    var body: some View {
        let offset = state.offset
        let positions = ScrollSlotLayout.positions(
            relatives: slots.map(\.relative),
            height: { relative in
                guard let slot = slots.first(where: { $0.relative == relative }) else { return fallbackHeight }
                return state.heights[slot.key] ?? fallbackHeight
            }
        )
        ZStack(alignment: .topLeading) {
            ForEach(slots) { slot in
                slot.view
                    .fixedSize(horizontal: false, vertical: true)
                    .onGeometryChange(for: CGFloat.self) { proxy in
                        proxy.size.height
                    } action: { height in
                        if abs((state.heights[slot.key] ?? -1) - height) > 0.5 {
                            state.heights[slot.key] = height
                        }
                    }
                    .offset(y: offset + (positions[slot.relative] ?? 0))
            }
        }
    }
}

enum ScrollSlotLayout {
    /// Top edge of each slot relative to the current page's top: pages after the current one
    /// follow its bottom edge, pages before it end at its top edge.
    static func positions(relatives: [Int], height: (Int) -> CGFloat) -> [Int: CGFloat] {
        var result: [Int: CGFloat] = [0: 0]
        var below: CGFloat = 0
        for relative in relatives.filter({ $0 > 0 }).sorted() {
            below += height(relative - 1)
            result[relative] = below
        }
        var above: CGFloat = 0
        for relative in relatives.filter({ $0 < 0 }).sorted(by: >) {
            above += height(relative)
            result[relative] = -above
        }
        return result
    }
}

/// Calls `onFrame(dt)` once per screen refresh (up to 120 Hz on ProMotion) until it returns
/// `false` or `stop()` is called -- drives the inertial fling, so each frame lands exactly on a
/// display refresh instead of whenever a `Task.sleep` happens to wake up.
final class DisplayLinkDriver: NSObject {
    private var link: CADisplayLink?
    private var lastTimestamp: CFTimeInterval?
    private var onFrame: ((CFTimeInterval) -> Bool)?

    var isRunning: Bool { link != nil }

    func start(_ onFrame: @escaping (CFTimeInterval) -> Bool) {
        stop()
        self.onFrame = onFrame
        let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
        link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
        link.add(to: .main, forMode: .common)
        self.link = link
    }

    func stop() {
        link?.invalidate()
        link = nil
        lastTimestamp = nil
        onFrame = nil
    }

    @objc private func tick(_ link: CADisplayLink) {
        defer { lastTimestamp = link.timestamp }
        guard let last = lastTimestamp else { return }
        // Clamp so a hitch (or returning from background) doesn't teleport the page.
        let dt = min(link.timestamp - last, 1.0 / 30)
        if onFrame?(dt) == false { stop() }
    }
}
