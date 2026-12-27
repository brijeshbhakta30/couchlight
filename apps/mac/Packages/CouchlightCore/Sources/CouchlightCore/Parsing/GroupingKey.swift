import Foundation

/// Reduces a title to a form that is the same however the file was named.
public enum GroupingKey {
    public static func make(_ title: String) -> String {
        var key = ""
        for character in title.replacingOccurrences(of: "&", with: " and ").lowercased() {
            if "'’‘`".contains(character) { continue }
            let isWord = character.unicodeScalars.allSatisfy(CharacterSet.alphanumerics.contains)
            key += isWord ? withoutAccent(character) : " "
        }
        key = key.split(separator: " ").joined(separator: " ")
        // A title made only of symbols still needs a key of its own.
        return key.isEmpty ? title.lowercased() : key
    }

    /// Only for Latin letters. In Japanese and Hindi the marks make a different letter.
    private static func withoutAccent(_ character: Character) -> String {
        let decomposed = String(character).decomposedStringWithCanonicalMapping
        guard let base = decomposed.unicodeScalars.first, base.value < 0x250 else {
            return String(character).precomposedStringWithCanonicalMapping
        }
        return decomposed.folding(options: .diacriticInsensitive, locale: nil)
    }
}
