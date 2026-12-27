import AetherEngine
import SwiftUI

/// Draws the current subtitles over the video. The engine decodes them but never draws them.
struct SubtitleOverlay: View {
    let model: SubtitleModel

    var body: some View {
        GeometryReader { geometry in
            let video = videoFrame(in: geometry.size)
            ZStack(alignment: .topLeading) {
                ForEach(imageCues, id: \.cue.id) { item in
                    let frame = frame(of: item.image, in: video)
                    Image(decorative: item.image.cgImage, scale: 1)
                        .resizable()
                        .frame(width: frame.width, height: frame.height)
                        .position(x: frame.midX, y: frame.midY)
                }
                ForEach(anchoredCues) { cue in
                    if let point = cue.placement?.position {
                        text(cue, height: video.height)
                            .fixedSize()
                            .modifier(
                                Anchored(
                                    at: CGPoint(
                                        x: video.minX + point.x * video.width,
                                        y: video.minY + point.y * video.height),
                                    alignment: Self.alignment(cue)))
                    }
                }
                ForEach(1...9, id: \.self) { position in
                    stack(at: position, height: video.height)
                        .frame(width: video.width, height: video.height)
                        .position(x: video.midX, y: video.midY)
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    // MARK: - Text

    private var anchoredCues: [SubtitleCue] {
        model.visibleCues.filter { $0.text != nil && $0.placement?.position != nil }
    }

    /// Cues that share one of the nine standard positions, stacked so they do not overlap.
    @ViewBuilder private func stack(at position: Int, height: CGFloat) -> some View {
        let cues = model.visibleCues.filter {
            $0.text != nil && $0.placement?.position == nil
                && ($0.placement?.alignment ?? 2) == position
        }
        if !cues.isEmpty {
            let alignment = Self.alignment(position)
            VStack(alignment: alignment.horizontal, spacing: 2) {
                ForEach(cues) { text($0, height: height) }
            }
            .padding(height * 0.05)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
        }
    }

    private func text(_ cue: SubtitleCue, height: CGFloat) -> some View {
        let outline = max(height * 0.002, 0.5)
        return styledText(cue)
            .font(.system(size: max(height * 0.05, 12), weight: .semibold))
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            // Show every line, even when a cue is taller than the video.
            .fixedSize(horizontal: false, vertical: true)
            // A dark edge keeps the text readable on any picture.
            .shadow(color: .black, radius: outline)
            .shadow(color: .black, radius: outline)
            .shadow(color: .black, radius: outline * 2, y: outline)
    }

    private func styledText(_ cue: SubtitleCue) -> Text {
        guard case .richText(let runs) = cue.body else { return Text(verbatim: cue.text ?? "") }
        return runs.reduce(Text(verbatim: "")) { result, run in
            var part = Text(verbatim: run.text)
            if let color = run.color {
                part = part.foregroundStyle(
                    Color(
                        .sRGB, red: Double(color.r) / 255, green: Double(color.g) / 255,
                        blue: Double(color.b) / 255))
            }
            if run.isBold { part = part.bold() }
            if run.isItalic { part = part.italic() }
            if run.isUnderlined { part = part.underline() }
            if run.isStruckThrough { part = part.strikethrough() }
            return Text("\(result)\(part)")
        }
    }

    /// Subtitle formats number the nine positions like a keypad: 1 is bottom left, 9 is top right.
    private static func alignment(_ keypad: Int) -> Alignment {
        let horizontal: [HorizontalAlignment] = [.leading, .center, .trailing]
        let vertical: [VerticalAlignment] = [.bottom, .center, .top]
        let index = min(max(keypad, 1), 9) - 1
        return Alignment(horizontal: horizontal[index % 3], vertical: vertical[index / 3])
    }

    private static func alignment(_ cue: SubtitleCue) -> Alignment {
        alignment(cue.placement?.alignment ?? 2)
    }

    // MARK: - Pictures

    private var imageCues: [(cue: SubtitleCue, image: SubtitleImage)] {
        model.visibleCues.compactMap { cue in
            if case .image(let image) = cue.body { (cue, image) } else { nil }
        }
    }

    /// Picture subtitles are placed on a canvas that can be taller than the video, when black bars
    /// were cropped off. The canvas is as wide as the video and centred on it.
    private func frame(of image: SubtitleImage, in video: CGRect) -> CGRect {
        var canvas = video
        let coded = model.codedSize
        if image.canvasSize.width > 0, coded.width > 0, coded.height > 0 {
            let codedHeight = image.canvasSize.height * coded.width / image.canvasSize.width
            let height = codedHeight * video.height / coded.height
            canvas = CGRect(
                x: video.minX, y: video.midY - height / 2, width: video.width, height: height)
        }
        return CGRect(
            x: canvas.minX + image.position.minX * canvas.width,
            y: canvas.minY + image.position.minY * canvas.height,
            width: image.position.width * canvas.width,
            height: image.position.height * canvas.height)
    }

    // MARK: - Geometry

    /// Where the video sits inside the view, without the black bars.
    private func videoFrame(in size: CGSize) -> CGRect {
        let video = model.displaySize
        guard video.width > 0, video.height > 0 else { return CGRect(origin: .zero, size: size) }
        let scale = min(size.width / video.width, size.height / video.height)
        let fitted = CGSize(width: video.width * scale, height: video.height * scale)
        return CGRect(
            x: (size.width - fitted.width) / 2, y: (size.height - fitted.height) / 2,
            width: fitted.width, height: fitted.height)
    }
}

/// Places a view so that the given edge or corner of it sits on a point.
private struct Anchored: ViewModifier {
    let point: CGPoint
    let alignment: Alignment

    init(at point: CGPoint, alignment: Alignment) {
        self.point = point
        self.alignment = alignment
    }

    func body(content: Content) -> some View {
        content
            .alignmentGuide(.leading) { $0[alignment.horizontal] - point.x }
            .alignmentGuide(.top) { $0[alignment.vertical] - point.y }
    }
}
