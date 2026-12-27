import AppKit
import SwiftUI

/// The layer mpv draws into, through Vulkan and MoltenVK.
final class VideoLayer: CAMetalLayer {
    /// MoltenVK briefly sets a 1x1 size to finish a frame, which flickers and can stick.
    /// See https://github.com/mpv-player/mpv/pull/13651
    override var drawableSize: CGSize {
        get { super.drawableSize }
        set {
            if newValue.width > 1, newValue.height > 1 { super.drawableSize = newValue }
        }
    }

    /// macOS only switches the screen to HDR when this is set on the main thread, but MoltenVK
    /// sets it from mpv's video thread. Not waiting here avoids a deadlock.
    override var wantsExtendedDynamicRangeContent: Bool {
        get { super.wantsExtendedDynamicRangeContent }
        set {
            if Thread.isMainThread {
                super.wantsExtendedDynamicRangeContent = newValue
            } else {
                // Safe to hand over: the main thread is where Core Animation expects this change.
                nonisolated(unsafe) let layer = self
                DispatchQueue.main.async { layer.setExtendedRange(newValue) }
            }
        }
    }

    private func setExtendedRange(_ enabled: Bool) {
        super.wantsExtendedDynamicRangeContent = enabled
    }
}

/// Hosts the video layer and reports when its pixel size changes.
final class VideoSurface: NSView {
    let videoLayer = VideoLayer()
    /// Called after the pixel size changed, repeatedly while the window is being resized.
    var onResize: ((CGSize) -> Void)?
    /// Tracked here because `CAMetalLayer` can update its own `drawableSize` before `layout()`.
    private var reportedSize = CGSize.zero

    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 1280, height: 720))
        videoLayer.framebufferOnly = true
        videoLayer.backgroundColor = .black
        layer = videoLayer
        wantsLayer = true
        updateDrawableSize()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        updateDrawableSize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        updateDrawableSize()
    }

    private func updateDrawableSize() {
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let size = CGSize(
            width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        guard size != reportedSize else { return }
        reportedSize = size
        videoLayer.contentsScale = scale
        videoLayer.drawableSize = size
        onResize?(size)
    }
}

struct VideoSurfaceView: NSViewRepresentable {
    let surface: VideoSurface

    func makeNSView(context: Context) -> VideoSurface { surface }
    func updateNSView(_ view: VideoSurface, context: Context) {}
}
