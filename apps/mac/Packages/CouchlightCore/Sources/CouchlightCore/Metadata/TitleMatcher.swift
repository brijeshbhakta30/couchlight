import Foundation

/// Decides which of the titles found a show or movie is. A wrong poster is worse than none, so anything
/// doubtful is left for the user to choose.
enum TitleMatcher {
    struct Subject: Equatable, Sendable {
        var kind: TitleKind
        var title: String
        /// From the file names.
        var year: Int?
        /// The seasons in the library, without specials.
        var seasons: Set<Int> = []
    }

    struct Choice: Equatable {
        let title: FoundTitle
        /// Certain enough to merge shows because of it.
        let isConfident: Bool
    }

    /// The titles that could be it. More than one means that the name and year do not settle it.
    static func shortlist(for subject: Subject, from titles: [FoundTitle]) -> [FoundTitle] {
        let fitting = titles.compactMap { title in
            fit(title, to: subject).map { (title: title, fit: $0) }
        }
        guard let best = fitting.map(\.fit).max() else { return [] }
        return fitting.filter { $0.fit == best }.map(\.title)
    }

    /// - Parameter seasons: the season numbers of each show on the shortlist.
    static func choose(
        for subject: Subject, from shortlist: [FoundTitle], seasons: [MetadataID: Set<Int>] = [:]
    ) -> Choice? {
        let possible = shortlist.filter { title in
            guard subject.kind == .show, let known = seasons[title.id] else { return true }
            return subject.seasons.isSubset(of: known)
        }.sorted { $0.popularity > $1.popularity }
        guard let first = possible.first else { return nil }
        // Without a year, a common word could match a film that nobody has heard of.
        if subject.year == nil, first.popularity < 10 { return nil }
        guard possible.count > 1 else {
            let isExact = similarity(subject.title, first) == 1
            let isSameYear = subject.year == nil || subject.year == first.year
            return Choice(title: first, isConfident: isExact && isSameYear && shortlist.count == 1)
        }
        // Several share the name. Only an overwhelmingly better known one is a safe guess.
        if first.popularity >= 50, first.popularity >= possible[1].popularity * 10 {
            return Choice(title: first, isConfident: false)
        }
        // "Dark" is more likely to be "Dark" than "The Dark".
        let sameWords = possible.filter { GroupingKey.make($0.title) == GroupingKey.make(subject.title) }
        guard sameWords.count == 1, sameWords[0].popularity >= 10 else { return nil }
        return Choice(title: sameWords[0], isConfident: false)
    }

    /// How well a title fits, as a rank to compare, or `nil` if it does not.
    private static func fit(_ title: FoundTitle, to subject: Subject) -> Double? {
        let similarity = similarity(subject.title, title)
        guard similarity >= 0.9 else { return nil }
        guard let year = subject.year else { return similarity == 1 ? 1 : nil }
        guard let released = title.year else { return nil }
        if year == released { return 3 + similarity }
        guard similarity == 1 else { return nil }
        // Release dates differ by country, so a year either way can still be right.
        if abs(year - released) == 1 { return 2 }
        // The year in a show's name can be that of a later season.
        return subject.kind == .show && year > released ? 1 : nil
    }

    static func similarity(_ title: String, _ candidate: FoundTitle) -> Double {
        [candidate.title, candidate.originalTitle].compactMap { $0 }
            .map { similarity(simplified(title), simplified($0)) }.max() ?? 0
    }

    /// Ignores spaces, a leading "The", and the names that studios put in front.
    private static func simplified(_ title: String) -> String {
        var words = GroupingKey.make(title).split(separator: " ")
        while words.count > 1, let first = words.first, ["the", "a", "an", "marvels", "dcs"].contains(first) {
            words.removeFirst()
        }
        return words.joined()
    }

    /// 1 for the same text, less for every letter that differs.
    private static func similarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1 }
        // "Iron Man" and "Iron Man 2" are nearly the same letters, but not the same film.
        guard a.filter(\.isNumber) == b.filter(\.isNumber) else { return 0 }
        let (a, b) = (Array(a), Array(b))
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        var distances = Array(0...b.count)
        for i in 1...a.count {
            var diagonal = distances[0]
            distances[0] = i
            for j in 1...b.count {
                let changed = diagonal + (a[i - 1] == b[j - 1] ? 0 : 1)
                diagonal = distances[j]
                distances[j] = min(changed, distances[j] + 1, distances[j - 1] + 1)
            }
        }
        return 1 - Double(distances[b.count]) / Double(max(a.count, b.count))
    }
}
