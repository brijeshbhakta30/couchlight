import Foundation

/// Turns the many ways of writing a language ("en", "eng", "English", "pt-BR") into one short code.
public enum LanguageTag {
    /// Three-letter codes that differ from the standard ones but are common in video files.
    private static let bibliographic = [
        "alb": "sq", "arm": "hy", "baq": "eu", "bur": "my", "chi": "zh", "cze": "cs", "dut": "nl",
        "fre": "fr", "geo": "ka", "ger": "de", "gre": "el", "ice": "is", "mac": "mk", "mao": "mi",
        "may": "ms", "per": "fa", "rum": "ro", "slo": "sk", "tib": "bo", "wel": "cy",
    ]

    private static let codes: [String: String] = {
        var codes = bibliographic
        let english = Locale(identifier: "en")
        for language in Locale.LanguageCode.isoLanguageCodes {
            guard let short = language.identifier(.alpha2) else { continue }
            codes[short] = short
            if let long = language.identifier(.alpha3) { codes[long] = short }
            if let name = english.localizedString(forLanguageCode: short) {
                codes[name.lowercased()] = short
            }
        }
        // "Undetermined", "multiple" and similar say nothing about the language.
        for placeholder in ["und", "mul", "mis", "zxx"] { codes[placeholder] = nil }
        return codes
    }()

    /// The two-letter code, or `nil` if the text is not a language.
    public static func normalize(_ text: String) -> String? {
        let lowercased = text.lowercased()
        if let code = codes[lowercased] { return code }
        // A region after the language, as in "pt-BR".
        let parts = lowercased.split(whereSeparator: { $0 == "-" || $0 == "_" })
        guard parts.count == 2, (2...4).contains(parts[1].count) else { return nil }
        return codes[String(parts[0])]
    }
}
