import AppKit
import SwiftUI

/// The arithmetic behind the layout presets (BLUESKY.md, "Layout presets, not
/// modes"), kept apart from AppKit so it can be tested.
enum WindowLayout {
    /// How much of the screen, or of this window, the draft takes in a preset:
    /// half for Quoting, two thirds for Writing.
    enum Share: String {
        case half, twoThirds

        var fraction: CGFloat { self == .half ? 0.5 : 2.0 / 3.0 }
    }

    /// Where the last divider of a split goes so its last pane gets `fraction`
    /// of the split's width, dividers included.
    static func lastDividerPosition(total: CGFloat, divider: CGFloat, fraction: CGFloat) -> CGFloat {
        ((total - divider) * (1 - fraction)).rounded()
    }

    /// The draft window's frame for a share of the screen: the right-hand part
    /// of the visible frame. DataPoints takes the left-hand rest.
    static func draftFrame(in visible: CGRect, share: Share) -> CGRect {
        let width = (visible.width * share.fraction).rounded()
        return CGRect(x: visible.maxX - width, y: visible.minY, width: width, height: visible.height)
    }

    /// The share a `composer://draft?tile=half` link asks for, if any.
    static func share(for link: URL) -> Share? {
        URLComponents(url: link, resolvingAgainstBaseURL: false)?
            .queryItems?.first { $0.name == "tile" }?.value.flatMap(Share.init(rawValue:))
    }
}

/// Puts the split this view sits in at a preset's widths when `request`
/// changes. Divider drags afterwards are the user's, and `rememberSplitLayout`
/// keeps them.
struct SplitShareAnchor: NSViewRepresentable {
    let request: AppState.SplitRequest?

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ view: AnchorView, context: Context) {
        guard let request, request.id != view.appliedID else { return }
        view.appliedID = request.id
        // SwiftUI shows or hides panes for the preset in this same update;
        // place the divider once the split has them.
        DispatchQueue.main.async { view.apply(fraction: request.share.fraction) }
    }

    final class AnchorView: NSView {
        var appliedID: Int?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func apply(fraction: CGFloat) {
            var view = superview
            while let current = view, !(current is NSSplitView) { view = current.superview }
            guard let split = view as? NSSplitView, split.arrangedSubviews.count >= 2 else { return }
            let position = WindowLayout.lastDividerPosition(
                total: split.bounds.width, divider: split.dividerThickness, fraction: fraction)
            split.setPosition(position, ofDividerAt: split.arrangedSubviews.count - 2)
        }
    }
}

/// Moves the window this view sits in to a frame when `request` changes.
struct WindowFrameAnchor: NSViewRepresentable {
    let request: AppState.TileRequest?
    let draftID: String?

    func makeNSView(context: Context) -> AnchorView { AnchorView() }

    func updateNSView(_ view: AnchorView, context: Context) {
        guard let request, request.draftID == draftID, request.id != view.appliedID else { return }
        view.appliedID = request.id
        DispatchQueue.main.async { view.apply(request.share) }
    }

    final class AnchorView: NSView {
        var appliedID: Int?

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        private var pending: WindowLayout.Share?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let pending { apply(pending) }
        }

        func apply(_ share: WindowLayout.Share) {
            // A new draft window gets the request before it has a window.
            guard let window, let visible = (window.screen ?? NSScreen.main)?.visibleFrame else {
                pending = share
                return
            }
            pending = nil
            window.setFrame(WindowLayout.draftFrame(in: visible, share: share), display: true, animate: true)
        }
    }
}
