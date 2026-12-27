import CoreGraphics
import Foundation
import Libmpv
import os

/// Something mpv reported while running.
enum MPVEvent: Sendable {
    case fileLoaded
    /// Playback started, or resumed after a seek, and a frame is on screen.
    case playbackRestarted
    case fileFailed(String)
    case position(Double)
    case duration(Double)
    case paused(Bool)
    /// The selected subtitle track ID, or `nil` when subtitles are off.
    case subtitleTrack(String?)
}

/// A thin wrapper around one libmpv instance.
///
/// Commands are asynchronous on purpose. mpv's video thread sometimes waits for the main thread,
/// so a synchronous call from the main thread could deadlock. Only the `string(_:)` and
/// `number(_:)` getters block, and they must be called from a background thread.
///
/// `@unchecked Sendable`: libmpv handles may be used from any thread, `isShutDown` is protected
/// by a lock, and `sizeRefresh` is only used on `eventQueue`.
final class MPVClient: @unchecked Sendable {
    private static let log = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "Couchlight", category: "mpv")

    private let handle: OpaquePointer
    private let eventQueue = DispatchQueue(label: "mpv.events", qos: .userInitiated)
    private let onEvent: @Sendable (MPVEvent) -> Void
    private let isShutDown = OSAllocatedUnfairLock(initialState: false)
    /// Used on `eventQueue` only.
    private var sizeRefresh = SizeRefresh()

    private struct SizeRefresh {
        var isRunning = false
        var target = CGSize.zero
        var attemptsLeft = 0
        var croppedRows = 0
    }

    /// - Parameter windowID: address of the `CAMetalLayer` to draw into. The layer must outlive
    ///   this client.
    init?(
        windowID: Int64, options: [String: String],
        onEvent: @escaping @Sendable (MPVEvent) -> Void
    ) {
        guard let handle = mpv_create() else { return nil }
        self.handle = handle
        self.onEvent = onEvent

        var windowID = windowID
        mpv_set_option(handle, "wid", MPV_FORMAT_INT64, &windowID)
        for (name, value) in options {
            Self.check(mpv_set_option_string(handle, name, value), "option \(name)=\(value)")
        }
        mpv_request_log_messages(handle, "warn")

        let status = mpv_initialize(handle)
        guard status >= 0 else {
            Self.check(status, "initialize")
            mpv_terminate_destroy(handle)
            return nil
        }

        mpv_observe_property(handle, 0, "time-pos", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 0, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(handle, 0, "pause", MPV_FORMAT_FLAG)
        mpv_observe_property(handle, 0, "sid", MPV_FORMAT_STRING)

        mpv_set_wakeup_callback(
            handle,
            { context in
                guard let context else { return }
                let client = Unmanaged<MPVClient>.fromOpaque(context).takeUnretainedValue()
                client.eventQueue.async { client.drainEvents() }
            }, Unmanaged.passUnretained(self).toOpaque())
    }

    func command(_ arguments: String...) {
        guard !isShutDown.withLock({ $0 }) else { return }
        let status = Self.withCStrings(arguments) { mpv_command_async(handle, 0, $0) }
        Self.check(status, arguments.joined(separator: " "))
    }

    /// Reads a property. Blocks, so never call it from the main thread.
    func string(_ property: String) -> String? {
        dispatchPrecondition(condition: .notOnQueue(.main))
        guard !isShutDown.withLock({ $0 }),
            let value = mpv_get_property_string(handle, property)
        else { return nil }
        defer { mpv_free(value) }
        return String(cString: value)
    }

    /// Reads a numeric property. Blocks, so never call it from the main thread.
    func number(_ property: String) -> Double? {
        string(property).flatMap(Double.init)
    }

    /// The picture as mpv draws it, including subtitles. Blocks, so never call it from the main
    /// thread. MPVKit has no image encoder, so mpv's own "save screenshot" commands do not work.
    func capturePicture() -> CGImage? {
        dispatchPrecondition(condition: .notOnQueue(.main))
        guard !isShutDown.withLock({ $0 }) else { return nil }
        var result = mpv_node()
        let status = Self.withCStrings(["screenshot-raw", "window"]) {
            mpv_command_ret(handle, $0, &result)
        }
        guard status >= 0 else {
            Self.check(status, "screenshot-raw")
            return nil
        }
        defer { mpv_free_node_contents(&result) }
        return Self.image(from: result)
    }

    /// Makes mpv draw at `size`, in pixels. Call it after the layer's `drawableSize` changes.
    ///
    /// MPVKit's Metal output never reports a resize, so mpv would keep the old size until the
    /// next file. It does re-read the size when the picture's crop changes, so this crops a row
    /// or two until mpv reports the new size, then removes the crop.
    func refreshSurfaceSize(to size: CGSize) {
        eventQueue.async { [self] in
            sizeRefresh.target = size
            sizeRefresh.attemptsLeft = 8
            guard !sizeRefresh.isRunning else { return }
            sizeRefresh.isRunning = true
            attemptSizeRefresh()
        }
    }

    /// Runs on `eventQueue`.
    private func attemptSizeRefresh() {
        guard sizeRefresh.attemptsLeft > 0, let width = number("video-params/w"),
            let height = number("video-params/h"), height > 3
        else { return finishSizeRefresh() }
        sizeRefresh.attemptsLeft -= 1
        // mpv only notices a crop that differs from the last frame it drew, which may be from an
        // earlier attempt. Rotating through three values makes sure it does.
        sizeRefresh.croppedRows = sizeRefresh.croppedRows % 3 + 1
        let rows = sizeRefresh.croppedRows
        command("set", "video-crop", "\(Int(width))x\(Int(height) - rows)+0+0")
        awaitSizeRefresh(from: drawnSize, checksLeft: 15)
    }

    private func awaitSizeRefresh(from oldSize: CGSize, checksLeft: Int) {
        eventQueue.asyncAfter(deadline: .now() + .milliseconds(20)) { [self] in
            let size = drawnSize
            if size == sizeRefresh.target {
                finishSizeRefresh()
            } else if size != oldSize || checksLeft == 0 {
                // Either the target changed again meanwhile, or the video was paused before mpv
                // drew another frame.
                attemptSizeRefresh()
            } else {
                awaitSizeRefresh(from: oldSize, checksLeft: checksLeft - 1)
            }
        }
    }

    private func finishSizeRefresh() {
        sizeRefresh.isRunning = false
        command("set", "video-crop", "")
    }

    /// The size mpv is drawing at. Blocks, so never read it from the main thread.
    var drawnSize: CGSize {
        CGSize(width: number("osd-dimensions/w") ?? 0, height: number("osd-dimensions/h") ?? 0)
    }

    /// Stops playback and frees mpv. Must be awaited before the app exits.
    func shutDown() async {
        let wasShutDown = isShutDown.withLock { value in
            defer { value = true }
            return value
        }
        guard !wasShutDown else { return }
        mpv_set_wakeup_callback(handle, nil, nil)
        await withCheckedContinuation { continuation in
            eventQueue.async {
                mpv_terminate_destroy(self.handle)
                continuation.resume()
            }
        }
    }

    // MARK: - Events

    private func drainEvents() {
        while !isShutDown.withLock({ $0 }), let event = mpv_wait_event(handle, 0)?.pointee,
            event.event_id != MPV_EVENT_NONE
        {
            handleEvent(event)
        }
    }

    private func handleEvent(_ event: mpv_event) {
        switch event.event_id {
        case MPV_EVENT_FILE_LOADED:
            onEvent(.fileLoaded)
        case MPV_EVENT_PLAYBACK_RESTART:
            onEvent(.playbackRestarted)
        case MPV_EVENT_END_FILE:
            guard let end = event.data?.assumingMemoryBound(to: mpv_event_end_file.self).pointee,
                end.reason == MPV_END_FILE_REASON_ERROR
            else { return }
            onEvent(.fileFailed(String(cString: mpv_error_string(end.error))))
        case MPV_EVENT_PROPERTY_CHANGE:
            guard let property = event.data?.assumingMemoryBound(to: mpv_event_property.self)
            else { return }
            handleChange(of: property.pointee)
        case MPV_EVENT_COMMAND_REPLY:
            Self.check(event.error, "command")
        case MPV_EVENT_LOG_MESSAGE:
            guard let message = event.data?.assumingMemoryBound(to: mpv_event_log_message.self)
            else { return }
            let prefix = String(cString: message.pointee.prefix)
            let text = String(cString: message.pointee.text)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Messages can contain file paths, so they stay private in the system log.
            Self.log.warning("\(prefix, privacy: .public): \(text, privacy: .private)")
            #if DEBUG
                if PlaybackCheck.isRequested { print("  mpv[\(prefix)] \(text)") }
            #endif
        default:
            break
        }
    }

    private func handleChange(of property: mpv_event_property) {
        guard property.format != MPV_FORMAT_NONE, let data = property.data else { return }
        switch String(cString: property.name) {
        case "time-pos":
            onEvent(.position(data.load(as: Double.self)))
        case "duration":
            onEvent(.duration(data.load(as: Double.self)))
        case "pause":
            onEvent(.paused(data.load(as: CInt.self) != 0))
        case "sid":
            guard let value = data.load(as: UnsafePointer<CChar>?.self) else { return }
            let track = String(cString: value)
            onEvent(.subtitleTrack(track == "no" || track == "auto" ? nil : track))
        default:
            break
        }
    }

    /// Passes `strings` as the null-terminated array that mpv commands expect.
    private static func withCStrings(
        _ strings: [String], _ body: (UnsafeMutablePointer<UnsafePointer<CChar>?>) -> CInt
    ) -> CInt {
        var cStrings: [UnsafePointer<CChar>?] = strings.map { UnsafePointer(strdup($0)) }
        cStrings.append(nil)
        defer { cStrings.forEach { free(UnsafeMutablePointer(mutating: $0)) } }
        return body(&cStrings)
    }

    /// Converts the result of `screenshot-raw`, which is 8-bit BGR with an unused fourth byte.
    private static func image(from node: mpv_node) -> CGImage? {
        guard node.format == MPV_FORMAT_NODE_MAP, let list = node.u.list?.pointee else { return nil }
        var numbers: [String: Int] = [:]
        var pixels: Data?
        for index in 0..<Int(list.num) {
            let key = String(cString: list.keys[index]!)
            let value = list.values[index]
            if value.format == MPV_FORMAT_INT64 {
                numbers[key] = Int(value.u.int64)
            } else if value.format == MPV_FORMAT_BYTE_ARRAY, let bytes = value.u.ba?.pointee {
                pixels = Data(bytes: bytes.data, count: bytes.size)
            }
        }
        guard let width = numbers["w"], let height = numbers["h"], let stride = numbers["stride"],
            let pixels, pixels.count >= stride * height,
            let provider = CGDataProvider(data: pixels as CFData)
        else { return nil }
        return CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
            bytesPerRow: stride, space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGBitmapInfo(
                rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue
                    | CGBitmapInfo.byteOrder32Little.rawValue),
            provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    private static func check(_ status: CInt, _ action: String) {
        guard status < 0 else { return }
        let reason = String(cString: mpv_error_string(status))
        log.error("\(action, privacy: .private) failed: \(reason, privacy: .public)")
        #if DEBUG
            if PlaybackCheck.isRequested { print("  mpv error: \(action): \(reason)") }
        #endif
    }
}
