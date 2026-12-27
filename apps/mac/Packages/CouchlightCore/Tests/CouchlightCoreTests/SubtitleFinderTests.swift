import Foundation
import Testing

@testable import CouchlightCore

private let video = URL(filePath: "/films/Film.mkv")

private func match(_ paths: [String], isOnlyVideo: Bool = false) -> [SubtitleFile] {
    SubtitleFinder.match(
        paths.map { URL(filePath: "/films/" + $0) }, to: video, isOnlyVideo: isOnlyVideo)
}

@Test func matchesNameAndTags() {
    let files = match(["Film.eng.forced.srt", "film.SRT", "Film.en.sdh.srt", "Film.pt-BR.ass"])
    #expect(files.count == 4)
    #expect(files[0].match == .sameName)
    let forced = files.first { $0.isForced }
    #expect(forced?.language == "en")
    #expect(files.first { $0.isHearingImpaired }?.language == "en")
    #expect(files.first { $0.url.pathExtension == "ass" }?.language == "pt")
}

@Test func ignoresOtherVideosSubtitles() {
    #expect(match(["Film 2.srt", "Film 2.en.srt", "Filmed.srt", "Other.srt", "Film.txt"]).isEmpty)
}

@Test func tellsHindiFromHearingImpaired() {
    #expect(match(["Film.hi.srt"])[0].language == "hi")
    #expect(!match(["Film.hi.srt"])[0].isHearingImpaired)
    let file = match(["Film.en.hi.srt"])[0]
    #expect(file.language == "en" && file.isHearingImpaired)
}

@Test func matchesFolderNamedAfterVideo() {
    let files = match(["Subs/Film/2_English.srt", "Subs/Other/2_English.srt", "Subs/3_French.srt"])
    #expect(files.map(\.match) == [.ownFolder])
    #expect(files[0].language == "en")
}

@Test func onlyVideoInFolder() {
    #expect(match(["release.srt"], isOnlyVideo: true)[0].isCertain)
    #expect(match(["a.srt", "b.srt"], isOnlyVideo: true).allSatisfy({ !$0.isCertain }))
    #expect(match(["Subs/English.srt", "Subs/German.srt"], isOnlyVideo: true).allSatisfy({ $0.isCertain }))
}

@Test func picksPreferredLanguage() {
    let files = match(["Film.en.sdh.srt", "Film.en.srt", "Film.fr.srt", "Film.en.forced.srt"])
    let best = SubtitleFinder.best(of: files, languages: ["de", "en"])
    #expect(best?.url.lastPathComponent == "Film.en.srt")
    #expect(SubtitleFinder.best(of: files, languages: ["de"]) == nil)
    #expect(SubtitleFinder.best(of: match(["Film.srt"]), languages: ["de"]) != nil)
}

@Test func findsFilesOnDisk() throws {
    let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let own = root.appending(path: "Subs/Show.S01E01")
    try FileManager.default.createDirectory(at: own, withIntermediateDirectories: true)
    let files = [
        root.appending(path: "Show.S01E01.mkv"), root.appending(path: "Show.S01E02.mkv"),
        root.appending(path: "Show.S01E02.srt"), root.appending(path: "Show.S01E01.en.srt"),
        own.appending(path: "2_French.srt"),
    ]
    for file in files { try Data().write(to: file) }
    let found = SubtitleFinder.find(for: files[0])
    #expect(found.map(\.url.lastPathComponent) == ["Show.S01E01.en.srt", "2_French.srt"])
}

@Test(arguments: [
    ("en", "en"), ("ENG", "en"), ("ger", "de"), ("deu", "de"), ("English", "en"), ("pt-BR", "pt"),
])
func normalizesLanguages(text: String, code: String) {
    #expect(LanguageTag.normalize(text) == code)
}

@Test(arguments: ["1080p", "2", "", "bluray", "und"])
func rejectsNonLanguages(text: String) {
    #expect(LanguageTag.normalize(text) == nil)
}

@Test func matchesTheSameEpisode() {
    let video = URL(filePath: "/shows/TvSeries.S01E03.1080p.WEB.mkv")
    let files = SubtitleFinder.match(
        ["TvSeries.S01E03.HDTV.eng.srt", "TvSeries.S01E04.HDTV.eng.srt", "Subs/1x03.srt", "Other.S01E03.srt"]
            .map { URL(filePath: "/shows/" + $0) }, to: video, isOnlyVideo: false)
    #expect(files.count == 3)
    #expect(files.allSatisfy { $0.match == .sameEpisode })
    #expect(files.first { $0.language == "en" }?.isCertain == true)
    // Another show's file is listed, but never turned on by itself.
    #expect(files.filter { !$0.isCertain }.map(\.url.lastPathComponent) == ["Other.S01E03.srt"])
}

@Test func titleWordsAreNotLanguages() {
    let video = URL(filePath: "/shows/It.S01E03.mkv")
    let files = SubtitleFinder.match(
        [URL(filePath: "/shows/It.S01E03.HDTV.srt")], to: video, isOnlyVideo: false)
    #expect(files.first?.language == nil)
}

@Test func opensPictureSubtitlesThroughTheirIndex() {
    let video = URL(filePath: "/v/Film.mkv")
    let files = ["/v/Film.sub", "/v/Film.idx", "/v/Film.en.sub"].map { URL(filePath: $0) }
    let found = SubtitleFinder.match(files, to: video, isOnlyVideo: false)
    #expect(found.map(\.url.lastPathComponent) == ["Film.idx", "Film.en.sub"])
}
