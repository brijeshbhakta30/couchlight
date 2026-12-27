import CouchlightCore
import Testing

@Test func recognisesVideoExtensions() {
    #expect(VideoFileExtensions.contains("mkv"))
    #expect(VideoFileExtensions.contains("MKV"))
    #expect(!VideoFileExtensions.contains("srt"))
    #expect(!VideoFileExtensions.contains("nut"))
    #expect(VideoFileExtensions.contains("NUT", added: ["nut"]))
}
