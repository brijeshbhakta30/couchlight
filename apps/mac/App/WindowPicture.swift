#if DEBUG
    import AppKit

    /// Saves a picture of one of the app's own windows, for checking how it looks.
    @MainActor
    enum WindowPicture {
        /// An app may capture its own windows without permission, but Swift hides the function.
        static func save(_ window: NSWindow, to url: URL) {
            typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            guard let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage")
            else { return print("  window picture=FAILED") }
            let capture = unsafeBitCast(symbol, to: Capture.self)
            let onlyThisWindow: UInt32 = 1 << 3
            let withoutShadow: UInt32 = 1
            let image = capture(.null, onlyThisWindow, UInt32(window.windowNumber), withoutShadow)?
                .takeRetainedValue()
            let png = image.flatMap {
                NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:])
            }
            print("  window picture=\((try? png?.write(to: url)) != nil ? "saved" : "FAILED")")
        }
    }
#endif
