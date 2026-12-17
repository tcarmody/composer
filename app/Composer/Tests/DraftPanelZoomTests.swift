import AppKit
import SwiftUI
import Testing

@testable import Composer
import DPUI

@MainActor
private final class PanelModel: ObservableObject {
    @Published var text = NSAttributedString(
        string: String(repeating: "A long line of draft text that has to wrap. ", count: 200),
        attributes: [.font: NSFont.systemFont(ofSize: 15)]
    )
    @Published var scale: CGFloat
    init(scale: CGFloat) { self.scale = scale }
}

/// The main window's layout around the Draft panel, reduced to the split view and the editor.
private struct PanelHost: View {
    @ObservedObject var model: PanelModel
    let commands: RichTextCommandsHolder

    var body: some View {
        HSplitView {
            Color.clear.frame(minWidth: 300, maxWidth: .infinity, maxHeight: .infinity)
            VStack(spacing: 0) {
                Text("Title").frame(maxWidth: .infinity, alignment: .leading)
                RichTextEditorHosted(attributed: $model.text, commands: commands)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .environment(\.paneFontScale, model.scale)
            .frame(maxHeight: .infinity)
            .frame(minWidth: 320, idealWidth: 420, maxWidth: 800)
        }
    }
}

@MainActor
private func firstView<T: NSView>(_ type: T.Type, in view: NSView) -> T? {
    if let match = view as? T { return match }
    for child in view.subviews {
        if let match = firstView(type, in: child) { return match }
    }
    return nil
}

/// The real editor, hosted by SwiftUI in a split view, because the bug needs both: SwiftUI
/// and AppKit resize the scroll view there, and an autoresizing text view took the panel's
/// unzoomed width, wider than the visible area, so lines ran off the right edge.
///
/// With that bug, starting at 1.0 fails the expectations below; starting zoomed never
/// settles, and AppKit stops the test process with "more Update Constraints passes than views".
@Suite(.serialized)
struct DraftPanelZoomTests {
    @MainActor
    @Test(arguments: [1.0, 1.3])
    func textStaysInsideThePanel(startingScale: Double) throws {
        let model = PanelModel(scale: CGFloat(startingScale))
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1500, height: 700),
            styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let host = NSHostingView(rootView: PanelHost(model: model, commands: RichTextCommandsHolder()))
        window.contentView = host

        func settle() {
            host.layoutSubtreeIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            host.layoutSubtreeIfNeeded()
        }
        settle()
        let scroll = try #require(firstView(ZoomingScrollView.self, in: host))
        let split = try #require(firstView(NSSplitView.self, in: host))
        let textView = try #require(scroll.documentView as? NSTextView)

        func expectFitted(_ label: String) {
            let visible = scroll.contentView.bounds
            #expect(abs(visible.origin.x) < 0.01, "leading edge, \(label)")
            #expect(abs(textView.frame.origin.x) < 0.01, "text origin, \(label)")
            #expect(abs(textView.frame.width - visible.width) < 1,
                    "text is \(textView.frame.width) wide, \(visible.width) visible, \(label)")
        }
        expectFitted("first layout at \(startingScale)x")

        for scale: CGFloat in [1.3, 1.15, 1.5, 1.3] {
            model.scale = scale
            settle()
            #expect(abs(scroll.magnification - scale) < 0.001)
            expectFitted("zoomed to \(scale)x")
            for width: CGFloat in [795, 330, 600] {
                split.setPosition(split.bounds.width - width - split.dividerThickness, ofDividerAt: 0)
                settle()
                #expect(abs(scroll.frame.width - width) < 2)
                expectFitted("\(width) pt wide at \(scale)x")
            }
        }
    }
}
