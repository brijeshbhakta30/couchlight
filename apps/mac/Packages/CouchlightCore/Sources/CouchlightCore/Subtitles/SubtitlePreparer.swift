import CryptoKit
import Foundation

/// Turns subtitle files the player cannot read as they are into ones it can. The original is never
/// changed: the new version goes in a temporary folder.
public enum SubtitlePreparer {
    public struct Prepared: Equatable, Sendable {
        /// The original file, or the converted copy.
        public let url: URL
        /// `nil` for subtitles made of pictures.
        public let encoding: SubtitleEncoding?
        /// Recognises the file by what is in it, so renaming it changes nothing.
        public let key: String
    }

    public enum Problem: Error { case tooLarge, unreadable }

    /// Reads the file, so call it off the main thread.
    /// - Parameter frameRate: the video's, for the format that counts frames instead of seconds.
    public static func prepare(
        _ file: URL, encoding chosen: SubtitleEncoding? = nil, language: String? = nil,
        frameRate: Double? = nil, in folder: URL
    ) throws -> Prepared {
        let type = file.pathExtension.lowercased()
        let size = try file.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        if type == "idx" || type == "sup" {
            // Picture subtitles can be large, and the start tells them apart.
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            let start = try handle.read(upToCount: 256 * 1024) ?? Data()
            return Prepared(url: file, encoding: nil, key: key(start + Data("\(size)".utf8)))
        }
        guard size < 30_000_000 else { throw Problem.tooLarge }
        let data = try Data(contentsOf: file)
        let key = key(data)
        let (text, encoding) = SubtitleText.decode(data, as: chosen, language: language)
        let converted: String
        var newType = type
        switch type {
        case "smi", "sami":
            converted = SubRip.make(SAMI.lines(in: text))
            newType = "srt"
        case "sub":
            converted = SubRip.make(MicroDVD.lines(in: text, frameRate: frameRate))
            newType = "srt"
        default:
            if encoding == .utf8, chosen == nil || String(data: data, encoding: .utf8) != nil {
                return Prepared(url: file, encoding: encoding, key: key)
            }
            converted = text
        }
        guard !converted.isEmpty else { throw Problem.unreadable }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(key)-\(encoding.rawValue).\(newType)"
        let url = folder.appending(path: name)
        try Data(converted.utf8).write(to: url, options: .atomic)
        return Prepared(url: url, encoding: encoding, key: key)
    }

    private static func key(_ data: Data) -> String {
        SHA256.hash(data: data).prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}

/// One line of a subtitle, in seconds.
struct SubtitleLine: Equatable {
    var start: Double
    var end: Double
    var text: String
}

/// Writes the format every player knows.
enum SubRip {
    static func make(_ lines: [SubtitleLine]) -> String {
        lines.enumerated().map { index, line in
            "\(index + 1)\n\(time(line.start)) --> \(time(line.end))\n\(line.text)\n"
        }.joined(separator: "\n")
    }

    private static func time(_ seconds: Double) -> String {
        let total = Int((max(seconds, 0) * 1000).rounded())
        return String(
            format: "%02d:%02d:%02d,%03d", total / 3_600_000, total / 60_000 % 60, total / 1000 % 60,
            total % 1000)
    }
}

/// `.smi` files: a kind of HTML where each line shows until the next one.
enum SAMI {
    static func lines(in text: String) -> [SubtitleLine] {
        // One file can hold several languages, told apart by class. Show the one with most lines.
        var byClass: [String: [(start: Double, text: String)]] = [:]
        let sync = /(?i)<sync\s[^>]*?start\s*=\s*["']?(-?\d+)[^>]*>/
        let marks = Array(text.matches(of: sync))
        for (index, mark) in marks.enumerated() {
            guard let time = Double(mark.output.1) else { continue }
            let end = index + 1 < marks.count ? marks[index + 1].range.lowerBound : text.endIndex
            let body = text[mark.range.upperBound..<end]
            let paragraphs = Array(body.matches(of: /(?i)<p\b([^>]*)>/))
            if paragraphs.isEmpty { byClass["", default: []].append((time / 1000, clean(body))) }
            for (number, paragraph) in paragraphs.enumerated() {
                let last = number + 1 < paragraphs.count ? paragraphs[number + 1].range.lowerBound : body.endIndex
                let name = paragraph.output.1.firstMatch(of: /(?i)class\s*=\s*["']?([\w-]+)/)
                byClass[name.map { $0.output.1.lowercased() } ?? "", default: []]
                    .append((time / 1000, clean(body[paragraph.range.upperBound..<last])))
            }
        }
        let filled = byClass.map { (name: $0.key, count: $0.value.count { !$0.text.isEmpty }) }
        guard let best = filled.max(by: { ($0.count, $1.name) < ($1.count, $0.name) }),
            let entries = byClass[best.name]?.sorted(by: { $0.start < $1.start })
        else { return [] }
        return entries.enumerated().compactMap { index, entry in
            guard !entry.text.isEmpty else { return nil }
            let end = index + 1 < entries.count ? entries[index + 1].start : entry.start + 5
            return end > entry.start ? SubtitleLine(start: entry.start, end: end, text: entry.text) : nil
        }
    }

    /// Keeps the styling that SubRip also has.
    private static func clean(_ html: Substring) -> String {
        var text = html.replacing(/(?s)<!--.*?-->/, with: "")
            .replacing(/\s+/, with: " ")
            .replacing(/(?i)<br\s*\/?>/, with: "\n")
            .replacing(/(?i)<(?!\/?(?:i|b|u)\s*>|font\s+color|\/font\s*>)[^>]*>/, with: "")
        for (name, character) in [
            ("&nbsp;", " "), ("&lt;", "<"), ("&gt;", ">"), ("&quot;", "\""), ("&#39;", "'"),
            ("&apos;", "'"), ("&amp;", "&"),
        ] { text = text.replacing(name, with: character) }
        return text.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

/// `.sub` files without an `.idx`: times are counted in frames.
enum MicroDVD {
    static func isMicroDVD(_ text: String) -> Bool {
        text.prefix(2000).contains(/(?m)^\s*\{\d+\}\{\d*\}/)
    }

    static func lines(in text: String, frameRate: Double?) -> [SubtitleLine] {
        var rate = frameRate.flatMap { $0 > 0 ? $0 : nil } ?? 23.976
        var lines: [SubtitleLine] = []
        for row in text.split(whereSeparator: \.isNewline) {
            guard let match = row.firstMatch(of: /^\s*\{(\d+)\}\{(\d*)\}(.*)$/),
                let start = Double(match.output.1)
            else { continue }
            let words = String(match.output.3)
            // The first line can give the frame rate the file was made for.
            if lines.isEmpty, start <= 1, let stated = Double(words.trimmingCharacters(in: .whitespaces)) {
                if (5...120).contains(stated) { rate = stated }
                continue
            }
            let end = Double(match.output.2) ?? start + 3 * rate
            guard end > start else { continue }
            let shown = words.split(separator: "|").map(style).joined(separator: "\n")
            if !shown.isEmpty { lines.append(SubtitleLine(start: start / rate, end: end / rate, text: shown)) }
        }
        return lines
    }

    private static func style(_ part: Substring) -> String {
        var tags: [String] = []
        for code in part.matches(of: /\{[yY]:([^}]*)\}/) {
            tags += code.output.1.lowercased().split(separator: ",").map(String.init)
                .filter { ["i", "b", "u"].contains($0) }
        }
        let text = part.replacing(/\{[a-zA-Z]:[^}]*\}/, with: "").trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return "" }
        let slash = text.hasPrefix("/")  // Some files mark italics this way.
        if slash { tags.append("i") }
        let words = slash ? String(text.dropFirst()) : text
        return tags.map { "<\($0)>" }.joined() + words + tags.reversed().map { "</\($0)>" }.joined()
    }
}
