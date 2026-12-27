import CoreGraphics

/// How the picture is fitted into the window.
public enum PictureShape: Hashable, Sendable {
    case original
    /// Squeezes or stretches the picture to a shape, for videos stored with the wrong one.
    case stretched(width: Int, height: Int)
    /// Cuts the edges off, for videos with black bars baked in.
    case cropped(width: Int, height: Int)
    /// Covers the whole window, cutting off what does not fit.
    case filled
}

/// Where the picture goes inside the window.
public struct PictureLayout: Equatable, Sendable {
    /// The part of the window that shows video.
    public let visible: CGRect
    /// The whole picture, including any part that was cut off.
    public let picture: CGRect

    public init(video: CGSize, window: CGSize, shape: PictureShape, zoom: Double = 1) {
        let bounds = CGRect(origin: .zero, size: window)
        guard video.width > 0, video.height > 0, window.width > 0, window.height > 0 else {
            visible = bounds
            picture = bounds
            return
        }
        let visible: CGRect
        let picture: CGRect
        switch shape {
        case .original:
            visible = Self.scale(video, to: bounds, by: min)
            picture = visible
        case .stretched(let width, let height):
            visible = Self.scale(CGSize(width: width, height: height), to: bounds, by: min)
            picture = visible
        case .cropped(let width, let height):
            visible = Self.scale(CGSize(width: width, height: height), to: bounds, by: min)
            picture = Self.scale(video, to: visible, by: max)
        case .filled:
            visible = bounds
            picture = Self.scale(video, to: bounds, by: max)
        }
        func zoomed(_ rect: CGRect) -> CGRect {
            let size = CGSize(width: rect.width * zoom, height: rect.height * zoom)
            return CGRect(
                x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                width: size.width, height: size.height)
        }
        self.visible = zoomed(visible).intersection(bounds)
        self.picture = zoomed(picture)
    }

    private static func scale(
        _ size: CGSize, to rect: CGRect, by choose: (CGFloat, CGFloat) -> CGFloat
    ) -> CGRect {
        let scale = choose(rect.width / size.width, rect.height / size.height)
        let scaled = CGSize(width: size.width * scale, height: size.height * scale)
        return CGRect(
            x: rect.midX - scaled.width / 2, y: rect.midY - scaled.height / 2,
            width: scaled.width, height: scaled.height)
    }
}
