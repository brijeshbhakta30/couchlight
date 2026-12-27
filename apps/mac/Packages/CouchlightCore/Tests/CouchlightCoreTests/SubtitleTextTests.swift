import Foundation
import Testing

@testable import CouchlightCore

private let russian = "1\n00:00:01,000 --> 00:00:03,000\nПривет, как дела сегодня вечером?\n\n2\n00:00:04,000 --> 00:00:06,000\nЯ не знаю, где он живёт. Может быть, завтра.\n"
private let samples: [(SubtitleEncoding, String?, String)] = [
    (.cyrillic, "ru", russian), (.cyrillicKOI8, "ru", russian), (.cyrillic, nil, russian),
    (.cyrillicKOI8, nil, russian),
    (.western, nil, "Où est-elle allée ? Ça m'est égal, à bientôt. Il était déjà très fatigué."),
    (.western, "fr", "Où est-elle allée ? Ça m'est égal, à bientôt."),
    (.centralEuropean, "pl", "Gdzie jesteś? Żółć, źdźbło i ćma są w łóżku."),
    (.greek, "el", "Πού είσαι; Δεν ξέρω τι να κάνω απόψε."),
    (.greek, nil, "Πού είσαι; Δεν ξέρω τι να κάνω απόψε. Θα σε δω αύριο το πρωί στο σπίτι."),
    (.hebrew, "he", "איפה אתה? אני לא יודע מה לעשות הערב."),
    (.arabic, "ar", "أين أنت؟ لا أعرف ماذا أفعل هذا المساء."),
    (.japanese, "ja", "どこにいるの？今夜何をすればいいのかわからない。"),
    (.japanese, nil, "どこにいるの？今夜何をすればいいのかわからない。明日の朝、家で会いましょう。"),
    (.simplifiedChinese, "zh", "你在哪里？我不知道今晚该做什么。"),
    (.korean, "ko", "어디에 있어요? 오늘 밤에 무엇을 해야 할지 모르겠어요."),
    (.korean, nil, "어디에 있어요? 오늘 밤에 무엇을 해야 할지 모르겠어요. 내일 아침에 집에서 만나요."),
    (.utf16, nil, russian), (.utf8, nil, russian),
]

@Test(arguments: samples.indices)
func decodesOldEncodings(index: Int) throws {
    let (encoding, language, text) = samples[index]
    let data = try #require(text.data(using: encoding.encoding))
    #expect(SubtitleText.decode(data, language: language).text == text)
}

@Test func theChosenEncodingWins() throws {
    let data = try #require("Żółć".data(using: .windowsCP1250))
    #expect(SubtitleText.decode(data, as: .centralEuropean).text == "Żółć")
    #expect(SubtitleText.decode(data, as: .cyrillic).text != "Żółć")
}

@Test func oneBrokenLetterDoesNotChangeTheEncoding() {
    var data = Data(String(repeating: "Привет, как дела?\n", count: 5).utf8)
    data.append(0xD0)
    #expect(SubtitleText.decode(data).encoding == .utf8)
}

@Test func readsSAMI() {
    let text = """
        <SAMI><HEAD><STYLE><!-- .KRCC {lang:ko-KR;} .ENCC {lang:en-US;} --></STYLE></HEAD><BODY>
        <SYNC Start=1000><P Class=ENCC>Hello &amp; <i>welcome</i><br>back
        <SYNC Start=2500><P Class=ENCC>&nbsp;
        <SYNC Start="4000"><P Class="ENCC"><font color="yellow">Tom:</font> Hi</P><P Class=KRCC>안녕
        <SYNC Start=5500><P Class=ENCC>Bye
        </BODY></SAMI>
        """
    #expect(
        SAMI.lines(in: text) == [
            SubtitleLine(start: 1, end: 2.5, text: "Hello & <i>welcome</i>\nback"),
            SubtitleLine(start: 4, end: 5.5, text: "<font color=\"yellow\">Tom:</font> Hi"),
            SubtitleLine(start: 5.5, end: 10.5, text: "Bye"),
        ])
}

@Test func readsMicroDVD() {
    let text = "{1}{1}25.000\n{25}{75}{y:i}Hello|there\r\n{100}{150}{c:$0000ff}/Red\n{200}{}Last\n"
    #expect(MicroDVD.isMicroDVD(text))
    #expect(
        MicroDVD.lines(in: text, frameRate: 24) == [
            SubtitleLine(start: 1, end: 3, text: "<i>Hello</i>\nthere"),
            SubtitleLine(start: 4, end: 6, text: "<i>Red</i>"),
            SubtitleLine(start: 8, end: 11, text: "Last"),
        ])
    #expect(MicroDVD.lines(in: "{24}{48}Hi", frameRate: 24) == [SubtitleLine(start: 1, end: 2, text: "Hi")])
}

@Test func convertsIntoATemporaryFolderOnly() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let temporary = folder.appending(path: "temporary")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = folder.appending(path: "Film.ru.srt")
    let data = try #require(russian.data(using: .windowsCP1251))
    try data.write(to: file)

    let prepared = try SubtitlePreparer.prepare(file, language: "ru", in: temporary)
    #expect(prepared.url.path.hasPrefix(temporary.path))
    #expect(try String(contentsOf: prepared.url, encoding: .utf8) == russian)
    #expect(try Data(contentsOf: file) == data)

    let plain = folder.appending(path: "Film.srt")
    try Data(russian.utf8).write(to: plain)
    #expect(try SubtitlePreparer.prepare(plain, in: temporary).url == plain)
    // The key follows the contents, not the name.
    let copy = folder.appending(path: "Other.srt")
    try Data(russian.utf8).write(to: copy)
    #expect(
        try SubtitlePreparer.prepare(plain, in: temporary).key == SubtitlePreparer.prepare(copy, in: temporary).key)
}

@Test func timing() {
    let later = SubtitleTiming(delay: 2)
    #expect(later.shownTime(of: 10) == 12)
    #expect(later.fileTime(at: 12) == 10)
    // Made for a 25 frame version, shown with a 23.976 one: an hour in, it is 2.5 minutes ahead.
    let speed = SubtitleTiming.speed(madeFor: 25, video: 23.976)
    let slower = SubtitleTiming(speed: speed)
    #expect(abs(slower.shownTime(of: 3600) - 3753.75) < 0.01)
    #expect(abs(slower.fileTime(at: slower.shownTime(of: 3600)) - 3600) < 0.0001)
    #expect(SubtitleTiming.frameRate(for: speed, video: 23.976) == 25)
    #expect(SubtitleTiming.frameRate(for: 1, video: 59.94) == 23.976)
    #expect(SubtitleTiming.frameRate(for: 1, video: 50) == 25)
    let matched = slower.matching(line: 100, heardAt: 110)
    #expect(abs(matched.shownTime(of: 100) - 110) < 0.0001)
}
