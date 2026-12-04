import Observation
import SwiftUI

/// Whether retained panel content is on screen.
///
/// A plain environment value rather than an observable written from
/// `onChange`: that write lands after the body that made the change, so the
/// session list spent one frame on its hidden snapshot before swapping to the
/// live one — a flicker at the start of every hover opening. The environment
/// travels with the same update that starts the reveal animation.
private struct PanelContentVisibleKey: EnvironmentKey {
    static let defaultValue = true
}

/// True while an opening panel is in its initial blackout and neither SwiftUI
/// rows nor hosted AppKit views (`NSScrollView`) should paint any pixels yet.
private struct PanelContentBlackoutKey: EnvironmentKey {
    static let defaultValue = false
}

/// The session list's scroll state, written by the probe that wraps it.
///
/// Observed rather than a plain environment value: only the pointer touches
/// it, so one frame of lag costs nothing, and the writing side (an
/// `NSViewRepresentable`) has nowhere to pass a value up.
@MainActor
@Observable
final class PanelScrolling {
    /// The list is being scrolled (a trackpad or wheel, or its scroller
    /// dragged). Labels change without their morph meanwhile: each morph is
    /// an animation, and with many sessions updating there is nearly always
    /// one running, every frame of which laid the panel out again while the
    /// list was trying to keep up with the pointer.
    var isScrolling = false
}

private struct PanelScrollingKey: EnvironmentKey {
    static let defaultValue: PanelScrolling? = nil
}

extension EnvironmentValues {
    var panelContentVisible: Bool {
        get { self[PanelContentVisibleKey.self] }
        set { self[PanelContentVisibleKey.self] = newValue }
    }

    var panelContentBlackout: Bool {
        get { self[PanelContentBlackoutKey.self] }
        set { self[PanelContentBlackoutKey.self] = newValue }
    }

    var panelScrolling: PanelScrolling? {
        get { self[PanelScrollingKey.self] }
        set { self[PanelScrollingKey.self] = newValue }
    }
}

private struct PanelContentHiddenAction: ViewModifier {
    @Environment(\.panelContentVisible) private var contentVisible
    let action: () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: contentVisible) { _, visible in
            if !visible { action() }
        }
    }
}

/// Once a minute while the panel's content is on screen, on the minute of
/// `anchor` (a session's age turns over on its own minute), and never while
/// retained content is hidden: a TimelineView kept in the collapsed list
/// would otherwise wake the island every minute for nobody to see. When the
/// content shows again the timeline starts from the current minute.
struct PanelMinuteSchedule: TimelineSchedule {
    var anchor = Date(timeIntervalSinceReferenceDate: 0)
    var paused: Bool

    func entries(from startDate: Date, mode: TimelineScheduleMode) -> Entries {
        Entries(upcoming: startDate, anchor: anchor, paused: paused)
    }

    struct Entries: Sequence, IteratorProtocol {
        var upcoming: Date?
        let anchor: Date
        let paused: Bool

        mutating func next() -> Date? {
            guard let date = upcoming else { return nil }
            if paused {
                upcoming = nil
            } else {
                let minutes = (date.timeIntervalSince(anchor) / 60).rounded(.down) + 1
                upcoming = anchor.addingTimeInterval(minutes * 60)
            }
            return date
        }
    }
}

extension View {
    /// Mirrors disappear cleanup when retained content is clipped shut.
    func onPanelContentHidden(perform action: @escaping () -> Void) -> some View {
        modifier(PanelContentHiddenAction(action: action))
    }
}

/// Reveals already laid-out content without rebuilding or reflowing its rows.
///
/// The content is laid out in the room the panel offers whether it shows or
/// not: its rows keep one size while the panel opens and closes, and the
/// session list's scroll area still shrinks to fit the window. Held at its
/// natural height instead, the list ran past a window shorter than the list's
/// budget (a taller notch, the remove-idle banner, a clamped window).
///
/// Once the panel has finished closing, the content waits outside the window.
/// Clipped and transparent, it still answered the pointer where it sat, under
/// the collapsed island: `.onHover` and `.help` ignore `allowsHitTesting`,
/// so moving across a browser's tabs below the notch showed card tooltips and
/// opened the island.
struct CollapsiblePanelContent<Content: View>: View {
    let expanded: Bool
    let width: CGFloat
    /// Cover drawn over the opening panel during the initial blackout so the
    /// shell opens in solid panel colour before the cards fade in.
    var coverColor: Color = .black
    @ViewBuilder let content: Content
    /// Closed, and done closing: the content is out of the window.
    @State private var settledClosed = true
    @State private var settleTask: Task<Void, Never>?
    @State private var scrolling = PanelScrolling()
    /// Monotonic timestamp when `expanded` last became false, so a reopen once
    /// the close is visually done (before the long spring settling tail ends)
    /// still gets the opening blackout.
    @State private var closedAt: TimeInterval = -.greatestFiniteMagnitude
    /// False while the content (including the hosted NSScrollView's alphaValue)
    /// is suppressed during the initial blackout so a MaskLayer desync cannot
    /// leak unclipped rows below the still-short cover overlay.
    @State private var contentReady = false
    /// False while the opening blackout holds the panel in solid `coverColor`,
    /// then flips to true to fade the cover out. Held false while settled closed
    /// (when height is 0) so the cover is already opaque on frame 0 of opening.
    @State private var contentRevealed = false
    @State private var revealTask: Task<Void, Never>?

    var body: some View {
        RevealLayout(revealed: expanded ? 1 : 0) {
            VStack(spacing: 0) { content }
                .frame(width: width)
                // Parking moves the content without animating: placed by the
                // layout, the move back rode the open spring, so a reopened
                // list flew in from its parking spot and bounced into place.
                .modifier(ParkingOffset(y: !expanded && settledClosed ? -RevealLayout.parkingDistance : 0))
                .opacity(contentReady ? 1 : 0)
        }
        // Solid panel-coloured cover sits above the hosted NSScrollView so
        // the first opening frames stay cleanly black before the list fades in.
        .overlay {
            coverColor
                .opacity(contentRevealed ? 0 : 1)
                .allowsHitTesting(false)
        }
        .clipped()
        .allowsHitTesting(expanded)
        .accessibilityHidden(!expanded)
        .environment(\.panelContentVisible, expanded)
        .environment(\.panelContentBlackout, !contentReady)
        .environment(\.panelScrolling, scrolling)
        .onChange(of: expanded, initial: true) { _, visible in
            settleTask?.cancel()
            settleTask = nil
            revealTask?.cancel()
            revealTask = nil
            // Opened or closed, the list isn't scrolling yet.
            if scrolling.isScrolling { scrolling.isScrolling = false }
            if visible {
                let wasParked = settledClosed
                let elapsedSinceClose = ProcessInfo.processInfo.systemUptime - closedAt
                // Only skip the blackout when catching a panel mid-close
                // (< 150 ms after collapse started); once visually shut, even
                // before the ~1 s spring settle finishes, treat it as a fresh open.
                let catchingMidClose = !wasParked && elapsedSinceClose < Self.midCloseCatchWindow
                settledClosed = false
                // No blackout for a panel caught mid-close, nor when the user
                // turned panel animations off: both show live content at once.
                if catchingMidClose || !NotchAnimation.panelMotionAllowed {
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        contentReady = true
                        contentRevealed = true
                    }
                    return
                }
                if contentReady || contentRevealed || !wasParked {
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        contentReady = false
                        contentRevealed = false
                    }
                }
                let blackout = Self.openingBlackoutDuration
                let armDelay = max(0.025, blackout - 0.02)
                let fadeDelay = max(0, blackout - armDelay)
                let fadeIn = Self.openingFadeInDuration
                revealTask = Task { @MainActor in
                    try? await Task.sleep(for: .seconds(armDelay))
                    guard !Task.isCancelled else { return }
                    // Un-hide the content (and NSScrollView) while the opaque
                    // cover is still on top, once MaskLayer has settled in slot.
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { contentReady = true }
                    if fadeDelay > 0 {
                        try? await Task.sleep(for: .seconds(fadeDelay))
                        guard !Task.isCancelled else { return }
                    }
                    withAnimation(.easeOut(duration: fadeIn)) {
                        contentRevealed = true
                    }
                }
            } else if !settledClosed {
                closedAt = ProcessInfo.processInfo.systemUptime
                let delay = NotchAnimation.panelMotionAllowed ? Self.closingDuration : 0
                // The closing animation still shows the content shrinking away.
                settleTask = Task { @MainActor in
                    if delay > 0 {
                        try? await Task.sleep(for: .seconds(delay))
                    }
                    guard !Task.isCancelled else { return }
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) {
                        settledClosed = true
                        contentReady = false
                        contentRevealed = false
                    }
                }
            }
        }
        .onDisappear {
            settleTask?.cancel()
            revealTask?.cancel()
        }
    }

    /// Reopening within this window after collapse started catches the still-open
    /// cards instead of flashing black over them.
    private static var midCloseCatchWindow: TimeInterval { 0.15 }

    /// Brief pure-panel blackout (~95 ms at 1x) before the session list fades
    /// in, hiding the first opening frames of the shell and the list.
    static var openingBlackoutDuration: TimeInterval {
        let scale = NotchAnimationMetrics.openResponse / NotchAnimationMetrics.baseOpenResponse
        return min(max(0.095 * scale, 0.045), 0.12)
    }

    /// Smooth fade-in of the session list once the opening blackout ends.
    static var openingFadeInDuration: TimeInterval {
        let scale = NotchAnimationMetrics.openResponse / NotchAnimationMetrics.baseOpenResponse
        return min(max(0.12 * scale, 0.06), 0.18)
    }

    /// How long the panel's close spring takes to settle, at the user's
    /// animation speed.
    static var closingDuration: TimeInterval {
        Spring(response: NotchAnimationMetrics.closeResponse, dampingRatio: 1).settlingDuration
    }
}

/// Lays its one subview out at the size its parent offers and takes up the
/// `revealed` fraction of that height, top first. Opening and closing animate
/// this one number: the subview is offered the same size on every frame, so
/// SwiftUI reuses its measurement instead of laying the rows out again.
struct RevealLayout: Layout {
    var revealed: CGFloat
    /// How far above its slot parked content waits, outside any window.
    static let parkingDistance: CGFloat = 100_000

    var animatableData: CGFloat {
        get { revealed }
        set { revealed = newValue }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        guard let content = subviews.first else { return .zero }
        let size = content.sizeThatFits(proposal)
        return CGSize(width: size.width, height: size.height * revealed)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        subviews.first?.place(at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading, proposal: proposal)
    }
}

/// Moves content by `y` without any animation: no animatable data, so an
/// animated transaction cannot interpolate the move, and moving lays nothing
/// out again.
struct ParkingOffset: GeometryEffect {
    var y: CGFloat

    var animatableData: EmptyAnimatableData {
        get { EmptyAnimatableData() }
        set {}
    }

    func effectValue(size: CGSize) -> ProjectionTransform {
        ProjectionTransform(CGAffineTransform(translationX: 0, y: y))
    }
}
