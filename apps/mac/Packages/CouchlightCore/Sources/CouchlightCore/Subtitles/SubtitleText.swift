import CoreFoundation
import Foundation

/// The ways older subtitle files store their letters. New ones are nearly always UTF-8.
public enum SubtitleEncoding: String, CaseIterable, Codable, Sendable {
    case utf8, utf16, western, centralEuropean, cyrillic, cyrillicKOI8, greek, turkish, hebrew, arabic,
        baltic, vietnamese, thai, japanese, japaneseEUC, simplifiedChinese, traditionalChinese, korean

    public var title: String {
        switch self {
        case .utf8: "Unicode (UTF-8)"
        case .utf16: "Unicode (UTF-16)"
        case .western: "Western European"
        case .centralEuropean: "Central European"
        case .cyrillic: "Cyrillic (Windows)"
        case .cyrillicKOI8: "Cyrillic (KOI8-R)"
        case .greek: "Greek"
        case .turkish: "Turkish"
        case .hebrew: "Hebrew"
        case .arabic: "Arabic"
        case .baltic: "Baltic"
        case .vietnamese: "Vietnamese"
        case .thai: "Thai"
        case .japanese: "Japanese (Shift JIS)"
        case .japaneseEUC: "Japanese (EUC)"
        case .simplifiedChinese: "Chinese, Simplified"
        case .traditionalChinese: "Chinese, Traditional"
        case .korean: "Korean"
        }
    }

    var encoding: String.Encoding {
        let code: CFStringEncodings
        switch self {
        case .utf8: return .utf8
        case .utf16: return .utf16
        case .western: return .windowsCP1252
        case .centralEuropean: return .windowsCP1250
        case .cyrillic: return .windowsCP1251
        case .greek: return .windowsCP1253
        case .turkish: return .windowsCP1254
        case .cyrillicKOI8: code = .KOI8_R
        case .hebrew: code = .windowsHebrew
        case .arabic: code = .windowsArabic
        case .baltic: code = .windowsBalticRim
        case .vietnamese: code = .windowsVietnamese
        case .thai: code = .dosThai
        case .japanese: code = .dosJapanese
        case .japaneseEUC: code = .EUC_JP
        case .simplifiedChinese: code = .GB_18030_2000
        case .traditionalChinese: code = .dosChineseTrad
        case .korean: code = .dosKorean
        }
        return String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(CFStringEncoding(code.rawValue)))
    }

    /// The likely encodings for a language, best first.
    static func usual(for language: String) -> [SubtitleEncoding] {
        switch language {
        case "ru", "uk", "bg", "sr", "mk", "be": [.cyrillic, .cyrillicKOI8]
        case "pl", "cs", "sk", "hu", "ro", "hr", "sl", "bs": [.centralEuropean]
        case "el": [.greek]
        case "tr", "az": [.turkish]
        case "he": [.hebrew]
        case "ar", "fa", "ur": [.arabic]
        case "lt", "lv", "et": [.baltic]
        case "vi": [.vietnamese]
        case "th": [.thai]
        case "ja": [.japanese, .japaneseEUC]
        case "zh": [.simplifiedChinese, .traditionalChinese]
        case "ko": [.korean]
        default: [.western]
        }
    }
}

/// Reads the text of a subtitle file.
public enum SubtitleText {
    /// - Parameters:
    ///   - chosen: what the user picked, which is always used.
    ///   - language: a two-letter code, if the filename says.
    public static func decode(
        _ data: Data, as chosen: SubtitleEncoding? = nil, language: String? = nil
    ) -> (text: String, encoding: SubtitleEncoding) {
        if let chosen { return (string(data, chosen) ?? lossy(data, chosen), chosen) }
        if data.starts(with: [0xEF, 0xBB, 0xBF]) {
            return (String(decoding: data.dropFirst(3), as: UTF8.self), .utf8)
        }
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) {
            return (string(data, .utf16) ?? lossy(data, .utf16), .utf16)
        }
        if let text = utf16WithoutMark(data) { return (text, .utf16) }
        if let text = String(data: data, encoding: .utf8) { return (text, .utf8) }
        // One damaged letter does not make a UTF-8 file something else.
        if let text = nearlyUTF8(data) { return (text, .utf8) }

        let candidates = language.map(SubtitleEncoding.usual) ?? []
        let decoded = candidates.compactMap { encoding in
            string(data, encoding).map { ($0, encoding, lowercaseShare($0)) }
        }
        // The two Cyrillic encodings swap capitals and small letters, so the wrong one shouts.
        if let best = decoded.max(by: { $0.2 < $1.2 }), language != "ja", language != "zh" {
            return (best.0, best.1)
        }
        if let first = decoded.first { return (first.0, first.1) }
        return guess(data)
    }

    private static func string(_ data: Data, _ encoding: SubtitleEncoding) -> String? {
        String(data: data, encoding: encoding.encoding)
    }

    /// Leaves out what cannot be read, instead of giving up on the whole file.
    private static func lossy(_ data: Data, _ encoding: SubtitleEncoding) -> String {
        if encoding == .utf8 { return String(decoding: data, as: UTF8.self) }
        // Cut-off files can end in half a letter.
        for dropped in 1...3 where data.count > dropped {
            if let text = string(data.dropLast(dropped), encoding) { return text }
        }
        let lines = data.split(separator: 0x0A, omittingEmptySubsequences: false)
        return lines.map { string(Data($0), encoding) ?? String(decoding: $0, as: UTF8.self) }
            .joined(separator: "\n")
    }

    /// Subtitles hold plenty of digits and spaces, so every other byte is zero.
    private static func utf16WithoutMark(_ data: Data) -> String? {
        let sample = [UInt8](data.prefix(400))
        guard sample.count >= 8 else { return nil }
        let even = stride(from: 0, to: sample.count, by: 2).count { sample[$0] == 0 }
        let odd = stride(from: 1, to: sample.count, by: 2).count { sample[$0] == 0 }
        let half = sample.count / 2
        if odd > half / 3, even < half / 20 + 1 { return String(data: data, encoding: .utf16LittleEndian) }
        if even > half / 3, odd < half / 20 + 1 { return String(data: data, encoding: .utf16BigEndian) }
        return nil
    }

    private static func nearlyUTF8(_ data: Data) -> String? {
        let text = String(decoding: data, as: UTF8.self)
        var broken = 0, good = 0
        for scalar in text.unicodeScalars where scalar.value > 127 {
            if scalar.value == 0xFFFD { broken += 1 } else { good += 1 }
        }
        return good > broken * 20 ? text : nil
    }

    private static func lowercaseShare(_ text: String) -> Double {
        var lower = 0, all = 0
        for scalar in text.unicodeScalars.lazy.filter({ $0.value > 127 }).prefix(4000) {
            all += 1
            if scalar.properties.isLowercase { lower += 1 }
        }
        return all == 0 ? 0 : Double(lower) / Double(all)
    }

    /// macOS takes KOI8 for Vietnamese. Russian that is nearly all small letters is unmistakable.
    private static func isKOI8(_ text: String) -> Bool {
        let letters = text.unicodeScalars.filter(\.properties.isAlphabetic)
        let small = letters.count { (0x430...0x45F).contains($0.value) }
        return small > 20 && small * 10 > letters.count * 7
    }

    private static func guess(_ data: Data) -> (String, SubtitleEncoding) {
        if let text = string(lettersOnly(data), .cyrillicKOI8), isKOI8(text), let all = string(data, .cyrillicKOI8) {
            return (all, .cyrillicKOI8)
        }
        var text: NSString?
        // The letters decide it, and half a letter at the end would spoil the guess.
        let found = NSString.stringEncoding(
            for: lettersOnly(data),
            encodingOptions: [
                .suggestedEncodingsKey: SubtitleEncoding.allCases.filter { $0 != .utf8 && $0 != .utf16 }
                    .map { $0.encoding.rawValue as NSNumber },
                .useOnlySuggestedEncodingsKey: true, .allowLossyKey: false,
            ], convertedString: &text, usedLossyConversion: nil)
        let encoding = SubtitleEncoding.allCases.first { $0.encoding.rawValue == found } ?? .western
        return (string(data, encoding) ?? lossy(data, encoding), encoding)
    }

    /// Only the lines that are not plain ASCII, because the rest say nothing about the encoding.
    private static func lettersOnly(_ data: Data) -> Data {
        var result = Data()
        for line in data.split(separator: 0x0A) where line.contains(where: { $0 > 127 }) {
            result.append(line)
            result.append(0x0A)
            if result.count > 100_000 { break }
        }
        return result
    }
}
