import Foundation

/// Case- and accent-insensitive text matching.
enum TextSearch {
    /// Whether the text contains the query, ignoring case and accents.
    static func matches(_ query: String, in text: String) -> Bool {
        return normalize(text).contains(normalize(query))
    }

    /// Folds case and diacritics.
    static func normalize(_ text: String) -> String {
        return text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }
}
