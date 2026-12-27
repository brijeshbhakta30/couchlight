#if DEBUG
    import AetherEngine
    import AppKit
    import CouchlightCore
    import SwiftUI

    /// Plays files given on the command line, prints measurements, then quits.
    ///
    ///     Couchlight --check [--seconds=5] [--window] [--subtitles] [--screenshots=folder]
    ///         [--close] [--log] [--seek=20] [--keys] [--hold=5] --file=path...
    ///
    /// - `--window` resizes the window and enters and leaves full screen during each file.
    /// - `--subtitles` turns on the first subtitle track before measuring.
    /// - `--screenshots` saves the video frame with the subtitles drawn over it.
    /// - `--close` finishes by closing the window during playback instead of quitting.
    /// - `--seek` seeks to a time instead of the middle, for clips that are shorter than they claim.
    /// - `--keys` presses the shortcuts and checks what each one did.
    /// - `--hold` keeps playing for a while at the end, for looking at the window. With
    ///   `--screenshots` it then saves a picture of the whole window, controls included.
    /// - `--log` prints the engine's own log.
    ///
    /// Everything starts with `--` because macOS treats a bare path as a document to open, and
    /// then does not show the main window. Run files one after another: playing several at once
    /// would distort the dropped frames.
    @MainActor
    enum PlaybackCheck {
        private static var player: PlayerModel { .shared }

        static func runIfRequested() async {
            guard has("--check"), let engine = player.engine else { return }
            setvbuf(stdout, nil, _IOLBF, 0)
            if has("--log") { EngineLog.handler = { print("  engine: \($0)") } }
            player.toggleMute()
            player.remembersFiles = false
            let seconds = values(of: "--seconds").first.flatMap(Double.init) ?? 5
            // macOS slows down windows that are covered by others, which would show up as drops.
            NSApp.activate(ignoringOtherApps: true)
            for file in values(of: "--file") {
                await check(URL(filePath: file), seconds: seconds, engine: engine)
            }
            print("done")
            if has("--close") {
                window?.performClose(nil)
            } else {
                NSApp.terminate(nil)
            }
        }

        private static func check(_ file: URL, seconds: Double, engine: AetherEngine) async {
            print("\n\(file.lastPathComponent)")
            let opened = ContinuousClock.now
            player.open(file)
            // Wait for this file to start loading, or the last one's state would be read instead.
            _ = await waitUntil { player.state == .loading || player.errorMessage != nil }
            guard
                await waitUntil({
                    player.errorMessage != nil
                        || (engine.hasFirstFrameReadyForDisplay && player.position > 0)
                }), player.errorMessage == nil
            else {
                print("  FAILED \(player.errorMessage ?? "nothing shown within 15 seconds")")
                return
            }
            let start = milliseconds(ContinuousClock.now - opened)
            if has("--subtitles"), player.subtitleTrackID == nil { player.cycleSubtitles(1) }
            try? await Task.sleep(for: .milliseconds(500))

            let dropsBefore = engine.liveTelemetry?.droppedFrameCount
            let from = player.position
            let began = ContinuousClock.now
            try? await Task.sleep(for: .seconds(seconds))
            let elapsed = (ContinuousClock.now - began) / .seconds(1)
            let rate = ((player.position - from) / elapsed).formatted(
                .number.precision(.fractionLength(2)))
            let dropped = engine.liveTelemetry?.droppedFrameCount.map { $0 - (dropsBefore ?? 0) }
            print(
                "  start=\(start) rate=\(rate) dropped=\(dropped.map(String.init) ?? "unknown")"
                    + " route=\(engine.videoRoute) audio=\(engine.audioDelivery)")
            print(
                "  codec=\(engine.sourceVideoCodecName ?? "-")"
                    + " size=\(engine.sourceVideoWidth)x\(engine.sourceVideoHeight)"
                    + " format=\(engine.videoFormat)"
                    + " audioTracks=\(engine.audioTracks.count)"
                    + " subtitleTracks=\(player.subtitleTracks.count)"
                    + " subtitles=\(selectedSubtitles)")
            if window?.occlusionState.contains(.visible) != true {
                print("  WARNING the window is covered, so dropped frames are not reliable")
            }
            if let folder = values(of: "--screenshots").first {
                await savePicture(of: file, in: folder, engine: engine)
            }
            if has("--window") { await checkWindow() }
            await checkControls(engine)
            if has("--keys") { await checkKeys() }
            if let hold = values(of: "--hold").first.flatMap(Double.init) {
                try? await Task.sleep(for: .seconds(hold))
                if let folder = values(of: "--screenshots").first { saveWindow(of: file, in: folder) }
            }
        }

        private static var selectedSubtitles: String {
            player.subtitleTracks.first { $0.id == player.subtitleTrackID }?.title ?? "off"
        }

        /// An app may capture its own windows without permission, but Swift hides the function.
        private static func saveWindow(of file: URL, in folder: String) {
            typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
            guard let window, let symbol = dlsym(dlopen(nil, RTLD_NOW), "CGWindowListCreateImage")
            else { return print("  window picture=FAILED") }
            let capture = unsafeBitCast(symbol, to: Capture.self)
            let onlyThisWindow: UInt32 = 1 << 3
            let withoutShadow: UInt32 = 1
            let image = capture(.null, onlyThisWindow, UInt32(window.windowNumber), withoutShadow)?
                .takeRetainedValue()
            let url = URL(filePath: folder)
                .appending(path: file.deletingPathExtension().lastPathComponent + "-window.png")
            let png = image.flatMap {
                NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:])
            }
            print("  window picture=\((try? png?.write(to: url)) != nil ? "saved" : "FAILED")")
        }

        // MARK: - Keys

        private static func checkKeys() async {
            // Leave room to move both ways, and keep time still so the sums are exact.
            if player.isPlaying { player.togglePause() }
            let left = "\u{F702}", right = "\u{F703}", up = "\u{F700}", down = "\u{F701}"

            if player.duration > 45 {
                await seekAndWait(20)
                await key("right", right) { near(30) }
                await key("left", left) { near(20) }
                press(right)
                press(right)
                await expect("right twice quickly") { near(40) }
                await key("cmd+ctrl+left", left, [.command, .control]) { near(37) }
                await key("cmd+shift+left", left, [.command, .shift]) { near(0) }
            } else {
                print("  too short to check the keys that seek")
            }
            await seekAndWait(min(20, player.duration / 2))
            let before = player.position
            await key("e", "e") { player.position > before && player.position < before + 0.1 }
            await key("shift+e", "E", .shift) { abs(player.position - before) < 0.05 }

            let volume = player.volume
            player.setVolume(0.5)
            await key("up", up) { abs(player.volume - 0.55) < 0.001 }
            await key("down", down) { abs(player.volume - 0.5) < 0.001 }
            await key("m", "m") { player.isMuted }
            player.setVolume(volume)
            player.toggleMute()

            await key("cmd+=", "=", .command) { player.speed == 1.25 }
            await key("cmd+-", "-", .command) { player.speed == 1 }
            await key("j", "j") { player.subtitles.delay == 0.05 }
            await key("h", "h") { player.subtitles.delay == 0 }
            await key("a", "a") { player.shape == PictureShape.stretches[0] }
            player.setShape(.original)
            await key("c", "c") { player.shape == PictureShape.crops[0] }
            player.setShape(.original)
            await key("z", "z") { player.zoom == 1.25 }
            await key("shift+z", "Z", .shift) { player.zoom == 1 }

            if player.subtitleTracks.count > 0 {
                let track = player.subtitleTrackID
                await key("s", "s") { player.subtitleTrackID != track }
                let next = player.subtitleTrackID
                await key("shift+s", "S", .shift) { (player.subtitleTrackID == nil) == (next != nil) }
            }
            if player.audioTracks.count > 1 {
                let track = player.audioTrackID
                await key("l", "l") { player.audioTrackID != track }
                _ = await waitUntil(seconds: 5) { player.state == .paused }
            }
            await key("g", "g") { player.audioDelay == 0.05 }
            await key("f", "f") { player.audioDelay == 0 }
            _ = await waitUntil(seconds: 5) { player.state == .paused }
            await key("space", " ") { player.isPlaying }
            await key("cmd+f", "f", .command) { PlayerWindow.isFullScreen }
            try? await Task.sleep(for: .seconds(1))
            await key("esc", "\u{1B}", code: 53) { !PlayerWindow.isFullScreen }
            try? await Task.sleep(for: .seconds(1))
            await key("t", "t") { player.dialog == .jumpToTime && window?.attachedSheet != nil }
            player.dialog = nil
            _ = await waitUntil(seconds: 3) { window?.attachedSheet == nil }

            // The end of a video, and starting again from there.
            let track = player.subtitleTrackID
            if !player.isPlaying { player.togglePause() }
            player.seek(to: player.duration - 0.5)
            await expect("reaches the end") { player.state == .ended }
            await key("space at the end", " ") { player.isPlaying && player.position < 2 }
            print("  same subtitles after restarting: \(player.subtitleTrackID == track ? "ok" : "FAILED")")
            await seekAndWait(1)
            player.markLoop()
            await expect("loop") { player.position > 2 }
            player.markLoop()
            await expect("loop goes back") { player.position < 1.8 && player.loopEnd != nil }
            await expect("loop plays on") { player.position > 1.9 }
            await expect("loop goes back again") { player.position < 1.8 }
            player.markLoop()
            if has("--snapshot") {
                await key("cmd+option+s", "s", [.command, .option]) {
                    player.notice == "Snapshot saved to Pictures"
                }
            }
            let file = player.url
            await key("cmd+right", right, .command) {
                player.url != file || player.notice?.hasPrefix("No next") == true
            }
            print("  next: \(player.url == file ? "none" : player.fileName ?? "-")")
        }

        private static func seekAndWait(_ time: Double) async {
            player.seek(to: time)
            _ = await waitUntil(seconds: 5) { near(time) }
        }

        /// Whether a seek has finished at this time, by the engine's own clock.
        private static func near(_ time: Double) -> Bool {
            player.engine?.isSeeking == false
                && abs((player.engine?.clock.currentTime ?? -1) - time) < 0.6
        }

        private static func key(
            _ name: String, _ characters: String, _ modifiers: NSEvent.ModifierFlags = [],
            code: UInt16 = 0, does condition: () -> Bool
        ) async {
            press(characters, modifiers, code: code)
            await expect(name, condition)
        }

        private static func expect(_ name: String, _ condition: () -> Bool) async {
            let worked = await waitUntil(seconds: 4, condition)
            print("  key \(name): \(worked ? "ok" : "FAILED at \(player.position)")")
        }

        /// Goes through the app's normal event handling, as a real key press does.
        private static func press(
            _ characters: String, _ modifiers: NSEvent.ModifierFlags = [], code: UInt16 = 0
        ) {
            guard
                let event = NSEvent.keyEvent(
                    with: .keyDown, location: .zero, modifierFlags: modifiers,
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window?.windowNumber ?? 0, context: nil, characters: characters,
                    charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
            else { return }
            NSApp.postEvent(event, atStart: false)
        }

        private static func checkControls(_ engine: AetherEngine) async {
            let target = values(of: "--seek").first.flatMap(Double.init) ?? player.duration / 2
            let began = ContinuousClock.now
            await engine.seek(to: target)
            let arrived = await waitUntil(seconds: 5) {
                abs(player.position - target) < 1.5 && !engine.isSeeking
            }
            let seek = arrived ? milliseconds(ContinuousClock.now - began) : "FAILED"

            if player.state == .ended {
                return print("  seek=\(seek) (the clip ended, so pausing was not checked)")
            }
            player.togglePause()
            try? await Task.sleep(for: .milliseconds(300))
            let held = player.position
            try? await Task.sleep(for: .milliseconds(400))
            let paused = player.state == .paused && player.position == held
            player.togglePause()
            let resumed = await waitUntil(seconds: 3) { player.position > held }
            print("  seek=\(seek) pause=\(paused ? "ok" : "FAILED") resume=\(resumed ? "ok" : "FAILED")")
        }

        private static func checkWindow() async {
            guard let window else { return print("  no window") }
            for size in [CGSize(width: 700, height: 800), CGSize(width: 1300, height: 500)] {
                window.setContentSize(size)
                await reportLayer("resize")
            }
            for label in ["full screen", "windowed"] {
                window.toggleFullScreen(nil)
                try? await Task.sleep(for: .seconds(1.2))
                await reportLayer(label)
            }
            player.togglePause()
            window.setContentSize(CGSize(width: 900, height: 600))
            await reportLayer("resize while paused")
            player.togglePause()
        }

        /// The video layer must fill the view, or the picture is cut off or misplaced.
        private static func reportLayer(_ label: String) async {
            // Give the window time to change, or the old size would be checked.
            try? await Task.sleep(for: .milliseconds(200))
            let fits = await waitUntil(seconds: 2) {
                guard let view = surface, let layer = view.layer?.sublayers?.first else { return false }
                return layer.frame.size == view.bounds.size
            }
            let size = surface?.bounds.size ?? .zero
            print("  \(label): \(Int(size.width))x\(Int(size.height)) \(fits ? "ok" : "MISMATCH")")
        }

        private static func savePicture(of file: URL, in folder: String, engine: AetherEngine) async {
            guard let frame = await engine.captureDisplayedFrame()?.image else {
                return print("  screenshot=FAILED")
            }
            let height = 720.0
            let size = CGSize(
                width: height * Double(frame.width) / Double(frame.height), height: height)
            let renderer = ImageRenderer(
                content: ZStack {
                    Image(decorative: frame, scale: 1).resizable()
                    SubtitleOverlay(
                        model: player.subtitles,
                        layout: PictureLayout(
                            video: player.subtitles.displaySize, window: size, shape: .original))
                }.frame(width: size.width, height: size.height))
            let url = URL(filePath: folder)
                .appending(path: file.deletingPathExtension().lastPathComponent + ".png")
            let png = renderer.cgImage.flatMap {
                NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:])
            }
            let saved = (try? png?.write(to: url)) != nil
            print("  screenshot=\(saved ? "saved" : "FAILED") cues=\(player.subtitles.visibleCues.count)")
        }

        // MARK: - Helpers

        private static var window: NSWindow? { PlayerWindow.current }

        private static var surface: AetherPlayerView? {
            func find(in view: NSView?) -> AetherPlayerView? {
                guard let view else { return nil }
                if let match = view as? AetherPlayerView { return match }
                return view.subviews.lazy.compactMap { find(in: $0) }.first
            }
            return find(in: window?.contentView)
        }

        private static func waitUntil(seconds: Double = 15, _ condition: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(seconds)
            while !condition() {
                guard ContinuousClock.now < deadline else { return false }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return true
        }

        private static func milliseconds(_ duration: Duration) -> String {
            "\(Int(duration / .milliseconds(1)))ms"
        }

        private static func has(_ flag: String) -> Bool { CommandLine.arguments.contains(flag) }

        private static func values(of flag: String) -> [String] {
            CommandLine.arguments.filter { $0.hasPrefix(flag + "=") }
                .map { String($0.dropFirst(flag.count + 1)) }
        }
    }
#endif
