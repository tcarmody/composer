import AppKit
import Foundation
import Testing

@testable import Composer

@Suite @MainActor struct BulletedRichContentTests {
    @Test func firstLineBaselineSitsInsideTheFirstLine() throws {
        let line = try #require(RichContentView.firstLine(of: "A key point.", scale: 1))
        #expect(line.baseline > 0)
        #expect(line.baseline < line.font.pointSize * 2)
    }

    @Test func baselineGrowsWithThePaneTextSize() throws {
        let actual = try #require(RichContentView.firstLine(of: "A key point.", scale: 1))
        let larger = try #require(RichContentView.firstLine(of: "A key point.", scale: 1.5))
        #expect(larger.baseline > actual.baseline)
        #expect(larger.font.pointSize > actual.font.pointSize)
    }

    @Test func emptyContentHasNoFirstLine() {
        #expect(RichContentView.firstLine(of: "   ", scale: 1) == nil)
    }
}
