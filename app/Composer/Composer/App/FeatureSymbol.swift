import Foundation

/// The SF Symbol for each model-backed feature. There is no shared "AI"
/// mark (no `sparkles`): a feature shows the symbol for what it does
/// (datapoints-common docs/UI-LANGUAGE.md, principle 6). DataPoints keeps
/// the same table.
enum FeatureSymbol {
    static let summarize = "text.line.3.summary"
    static let factCheck = "checkmark.seal"
    static let ask = "bubble.left.and.text.bubble.right"
    static let related = "link"
    static let style = "textformat.abc"
    /// Assist rewrites the selected text.
    static let assist = "pencil.line"
    /// The Settings pane for providers and models.
    static let modelSettings = "cpu"
}
