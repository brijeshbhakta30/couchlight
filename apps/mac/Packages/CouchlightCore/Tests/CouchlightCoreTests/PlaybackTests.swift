import CoreGraphics
import CouchlightCore
import Testing

private let wide = CGSize(width: 1920, height: 1080)

@Test func fitsThePicture() {
    let layout = PictureLayout(video: wide, window: CGSize(width: 1600, height: 1000), shape: .original)
    #expect(layout.visible == CGRect(x: 0, y: 50, width: 1600, height: 900))
    #expect(layout.picture == layout.visible)
}

@Test func stretchesThePicture() {
    let layout = PictureLayout(
        video: wide, window: CGSize(width: 1600, height: 900), shape: .stretched(width: 4, height: 3))
    #expect(layout.picture == CGRect(x: 200, y: 0, width: 1200, height: 900))
}

@Test func cropsThePicture() {
    let layout = PictureLayout(
        video: wide, window: CGSize(width: 1600, height: 900), shape: .cropped(width: 4, height: 3))
    #expect(layout.visible == CGRect(x: 200, y: 0, width: 1200, height: 900))
    #expect(layout.picture == CGRect(x: 0, y: 0, width: 1600, height: 900))
}

@Test func zoomStaysInsideTheWindow() {
    let window = CGSize(width: 1600, height: 900)
    let layout = PictureLayout(video: wide, window: window, shape: .original, zoom: 2)
    #expect(layout.visible == CGRect(origin: .zero, size: window))
    #expect(layout.picture == CGRect(x: -800, y: -450, width: 3200, height: 1800))
}

@Test func unknownSizeFillsTheWindow() {
    let layout = PictureLayout(video: .zero, window: wide, shape: .filled)
    #expect(layout.visible == CGRect(origin: .zero, size: wide))
}

@Test func timecodes() {
    #expect(Timecode.parse("90") == 90)
    #expect(Timecode.parse(" 1:30 ") == 90)
    #expect(Timecode.parse("1:02:03") == 3723)
    for text in ["", "a", "1:", "-5", "1:2:3:4", "nan", "inf"] { #expect(Timecode.parse(text) == nil) }
    #expect(Timecode.format(90) == "1:30")
    #expect(Timecode.format(3723) == "1:02:03")
    #expect(Timecode.format(.nan) == "0:00")
}
