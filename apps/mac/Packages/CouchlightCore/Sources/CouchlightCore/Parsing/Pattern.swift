import Foundation

/// A regular expression that ignores case.
struct Pattern: Sendable {
    struct Match {
        let before: String
        let after: String
        private let groups: [String?]

        subscript(_ group: Int) -> String? { groups.indices.contains(group) ? groups[group] : nil }

        fileprivate init(_ result: NSTextCheckingResult, in text: NSString) {
            before = text.substring(to: result.range.location)
            after = text.substring(from: NSMaxRange(result.range))
            groups = (0..<result.numberOfRanges).map {
                let range = result.range(at: $0)
                return range.location == NSNotFound ? nil : text.substring(with: range)
            }
        }
    }

    private let expression: NSRegularExpression

    /// Only for patterns written in the code, which the tests prove are valid.
    init(_ pattern: String) {
        expression = try! NSRegularExpression(pattern: pattern, options: .caseInsensitive)
    }

    func first(in text: String) -> Match? {
        let string = text as NSString
        return expression.firstMatch(in: text, range: NSRange(location: 0, length: string.length))
            .map { Match($0, in: string) }
    }

    func all(in text: String) -> [Match] {
        let string = text as NSString
        return expression.matches(in: text, range: NSRange(location: 0, length: string.length))
            .map { Match($0, in: string) }
    }
}
