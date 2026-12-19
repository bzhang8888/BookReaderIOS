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
}

/// Positions the three pre-built page slots by the live offset. The slot views are built once by
/// `ReaderView` (when the current page changes) and passed in as values; per-frame work here is
/// just three `.offset` changes.
struct ScrollPageStack<Previous: View, Current: View, Next: View>: View {
    let state: ScrollOffsetState
    let pageHeight: CGFloat
    let previous: Previous
    let current: Current
    let next: Next

    var body: some View {
        let offset = state.offset
        ZStack(alignment: .topLeading) {
            previous.offset(y: offset - pageHeight)
            current.offset(y: offset)
            next.offset(y: offset + pageHeight)
        }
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
