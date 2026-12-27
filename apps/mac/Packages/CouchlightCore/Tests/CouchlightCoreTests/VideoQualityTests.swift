import CouchlightCore
import Testing

@Test(arguments: [
    (3840, 2160, "4K"), (3840, 1600, "4K"), (4096, 1716, "4K"), (1920, 1080, "1080p"),
    (1920, 800, "1080p"), (1440, 1080, "1080p"), (1080, 1920, "1080p"), (1280, 720, "720p"),
    (1266, 720, "720p"), (960, 720, "720p"), (1024, 576, "576p"), (720, 480, "480p"),
    (640, 480, "480p"), (2560, 1440, "1440p"), (7680, 4320, "8K"),
])
func resolutionFromSize(width: Int, height: Int, label: String) {
    #expect(VideoQuality.Resolution(width: width, height: height)?.label == label)
}

@Test func tinyVideosHaveNoBadge() {
    #expect(VideoQuality.Resolution(width: 560, height: 224) == nil)
}

@Test(arguments: [
    ("Movie.2020.2160p.HDR10.mkv", ["4K", "HDR"]), ("Movie 4K DV.mkv", ["4K", "Dolby Vision"]),
    ("Movie.1080p.DoVi.mkv", ["1080p", "Dolby Vision"]), ("Movie.720p.mkv", ["720p"]),
    ("Movie.1920x800.mkv", ["1080p"]), ("Movie.480p.avi", ["480p"]), ("Holiday DV tape.avi", []),
    ("Movie.mkv", []), ("Show.1x05.mkv", []),
] as [(String, [String])])
func qualityFromName(name: String, badges: [String]) {
    #expect(VideoQuality(filename: name).badges == badges)
}

@Test func qualityOfSeveralVideos() {
    let uhd = VideoQuality(resolution: .p2160, range: .hdr), hd = VideoQuality(resolution: .p1080)
    #expect(VideoQuality.isBetter(uhd, hd) && !VideoQuality.isBetter(hd, uhd))
    #expect(VideoQuality.common(to: [uhd, uhd])?.badges == ["4K", "HDR"])
    #expect(VideoQuality.common(to: [uhd, hd])?.badges == [])
    #expect(VideoQuality.common(to: []) == nil)
}
