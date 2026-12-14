import AppKit
import Foundation
import SwiftUI
import Testing

@testable import Composer
import DPUI

/// A throwaway defaults domain, so the tests never touch the app's own.
private func scratchDefaults() -> UserDefaults {
    let name = "PaneFontSizesTests.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: name)!
    defaults.removePersistentDomain(forName: name)
    return defaults
}

@Suite struct FontScaleStepsTests {
    @Test func stepsAreAscendingAndIncludeActualSize() {
        #expect(FontScaleSteps.all == FontScaleSteps.all.sorted())
        #expect(FontScaleSteps.all.contains(FontScaleSteps.actual))
    }

    @Test func largerAndSmallerMoveOneStep() {
        #expect(FontScaleSteps.larger(than: 1.0) == 1.15)
        #expect(FontScaleSteps.smaller(than: 1.0) == 0.85)
        #expect(FontScaleSteps.larger(than: FontScaleSteps.largest) == nil)
        #expect(FontScaleSteps.smaller(than: FontScaleSteps.smallest) == nil)
    }

    @Test func clampSnapsToNearestStep() {
        #expect(FontScaleSteps.clamp(1.12) == 1.15)
        #expect(FontScaleSteps.clamp(40) == FontScaleSteps.largest)
        #expect(FontScaleSteps.clamp(-3) == FontScaleSteps.smallest)
        #expect(FontScaleSteps.clamp(.nan) == FontScaleSteps.actual)
    }
}

@MainActor
@Suite struct PaneFontSizesTests {
    @Test func startsAtActualSize() {
        let sizes = PaneFontSizes(defaults: scratchDefaults())
        for pane in FontPane.allCases {
            #expect(sizes.scale(for: pane) == 1.0)
            #expect(sizes.isActualSize(pane))
        }
    }

    @Test func eachPaneKeepsItsOwnSize() {
        let sizes = PaneFontSizes(defaults: scratchDefaults())
        sizes.increase(.editor)
        sizes.increase(.editor)
        sizes.decrease(.list)
        #expect(sizes.scale(for: .editor) == 1.3)
        #expect(sizes.scale(for: .list) == 0.85)
        #expect(sizes.scale(for: .sidePanel) == 1.0)
    }

    @Test func sizesSurviveARelaunch() {
        let defaults = scratchDefaults()
        let first = PaneFontSizes(defaults: defaults)
        first.increase(.sidePanel)
        first.decrease(.list)

        let second = PaneFontSizes(defaults: defaults)
        #expect(second.scale(for: .sidePanel) == 1.15)
        #expect(second.scale(for: .list) == 0.85)
        #expect(second.scale(for: .editor) == 1.0)
    }

    @Test func resetClearsTheStoredSize() {
        let defaults = scratchDefaults()
        let sizes = PaneFontSizes(defaults: defaults)
        sizes.increase(.editor)
        sizes.reset(.editor)
        #expect(sizes.isActualSize(.editor))
        #expect(defaults.object(forKey: FontPane.editor.defaultsKey) == nil)
    }

    @Test func stopsAtTheEnds() {
        let sizes = PaneFontSizes(defaults: scratchDefaults())
        for _ in 0..<20 { sizes.increase(.editor) }
        #expect(sizes.scale(for: .editor) == FontScaleSteps.largest)
        #expect(!sizes.canIncrease(.editor))
        #expect(sizes.canDecrease(.editor))
        for _ in 0..<20 { sizes.decrease(.editor) }
        #expect(sizes.scale(for: .editor) == FontScaleSteps.smallest)
        #expect(!sizes.canDecrease(.editor))
    }

    @Test func aStrayStoredValueSnapsToAStep() {
        let defaults = scratchDefaults()
        defaults.set(1.12, forKey: FontPane.list.defaultsKey)
        let sizes = PaneFontSizes(defaults: defaults)
        #expect(sizes.scale(for: .list) == 1.15)
    }
}

@Suite struct ScaledAppKitTextTests {
    @Test func scalingFontsResizesEveryRun() {
        let text = NSMutableAttributedString(
            string: "Hello",
            attributes: [.font: NSFont.systemFont(ofSize: 14)]
        )
        text.append(NSAttributedString(
            string: " world",
            attributes: [.font: NSFont.boldSystemFont(ofSize: 20)]
        ))
        let scaled = text.scalingFonts(by: 1.5)
        let first = scaled.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
        let second = scaled.attribute(.font, at: 6, effectiveRange: nil) as? NSFont
        #expect(first?.pointSize == 21)
        #expect(second?.pointSize == 30)
        #expect(second.map { NSFontManager.shared.traits(of: $0).contains(.boldFontMask) } == true)
        #expect(scaled.string == text.string)
    }

    @MainActor
    @Test func zoomedEditorRewrapsToTheVisibleWidth() {
        let scroll = ZoomingScrollView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 400, height: 300)
        let tv = scroll.documentView as! NSTextView
        tv.string = String(repeating: "word ", count: 400)

        scroll.magnification = 1.5
        scroll.layoutSubtreeIfNeeded()
        #expect(abs(tv.frame.width - scroll.contentView.bounds.width) < 1)

        scroll.setFrameSize(NSSize(width: 600, height: 300))
        scroll.magnification = 1.0
        scroll.layoutSubtreeIfNeeded()
        #expect(abs(tv.frame.width - scroll.contentView.bounds.width) < 1)
    }
}
