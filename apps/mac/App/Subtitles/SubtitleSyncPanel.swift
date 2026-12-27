import AetherEngine
import CouchlightCore
import SwiftUI

/// Fixes subtitles that come too early or too late. It floats over the video, so the effect of each
/// change can be seen straight away.
struct SubtitleSyncPanel: View {
    let player: PlayerModel
    @State private var typed = ""
    /// When someone started speaking, once the user has said so.
    @State private var heardAt: Double?
    @FocusState private var isTyping: Bool

    private var timing: SubtitleTiming { player.subtitles.timing }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Subtitle timing").font(.headline)
                Spacer()
                Button { player.showsSync = false } label: {
                    Label("Close", systemImage: "xmark").labelStyle(.iconOnly)
                }
                .buttonStyle(.plain)
            }
            if player.subtitleTrackID == nil {
                Text("Turn on subtitles first.").foregroundStyle(.secondary)
            } else if let heardAt {
                picker(heardAt)
            } else {
                delay
                speed
                Divider()
                Button("Someone Starts Speaking Now") {
                    if player.isPlaying { player.togglePause() }
                    heardAt = player.position
                }
                .help("Press this as a line begins, then pick the line. The delay is worked out for you.")
                Divider()
                HStack {
                    Button("Reset") { player.setSubtitleTiming(SubtitleTiming()) }
                        .disabled(timing.isUnchanged)
                    Spacer()
                    if player.canUseTimingForSeason {
                        Button("Use for the Rest of This Season") { player.useTimingForSeason() }
                    }
                }
            }
        }
        .padding(16)
        .frame(width: 340)
        .foregroundStyle(.white)
        // Dark enough to read over any picture.
        .background(.black.opacity(0.85), in: .rect(cornerRadius: 12))
        .environment(\.colorScheme, .dark)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Subtitle timing")
    }

    private var delay: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Subtitles are \(PlayerModel.describe(delay: timing.delay))").monospacedDigit()
            HStack {
                step("Earlier", -1)
                step("Later", 1)
                Spacer()
                TextField("Seconds", text: $typed)
                    .frame(width: 70)
                    .focused($isTyping)
                    .onSubmit(useTyped)
                    .help("An exact delay in seconds. Use a minus sign for earlier.")
                Button("Set", action: useTyped).disabled(typedDelay == nil)
            }
            Text("Each press moves them 0.1 s, or 1 s with Shift.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func step(_ title: String, _ direction: Double) -> some View {
        Button(title) {
            let isLarge = NSEvent.modifierFlags.contains(.shift)
            player.changeSubtitleDelay(by: direction * (isLarge ? 1 : 0.1))
        }
        .buttonRepeatBehavior(.enabled)
    }

    private var typedDelay: Double? {
        (try? Double(typed, format: .number)) ?? Double(typed.replacing(",", with: "."))
    }

    private func useTyped() {
        guard let typedDelay else { return }
        player.setSubtitleDelay(typedDelay)
        typed = ""
        // The keys belong to the player again.
        isTyping = false
    }

    @ViewBuilder private var speed: some View {
        if player.canChangeSubtitleSpeed {
            VStack(alignment: .leading, spacing: 6) {
                Picker(
                    "Made for",
                    selection: Binding(
                        get: { player.subtitleFrameRate ?? 0 }, set: { player.setSubtitleSpeed(madeFor: $0) })
                ) {
                    ForEach(SubtitleTiming.frameRates, id: \.self) { Text($0.formatted()).tag($0) }
                }
                .pickerStyle(.segmented)
                Text("Frames per second. Try another if they drift further out over time.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func picker(_ time: Double) -> some View {
        let lines = player.subtitles.lines(near: time)
        let nearest = lines.min {
            abs(timing.shownTime(of: $0.startTime) - time) < abs(timing.shownTime(of: $1.startTime) - time)
        }
        return VStack(alignment: .leading, spacing: 10) {
            Text(lines.isEmpty ? "These subtitles have no text to pick from here." : "Which line was it?")
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(lines) { line in
                            Button { choose(line, heardAt: time) } label: {
                                Text((line.text ?? "").replacing("\n", with: " "))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(6)
                                    .contentShape(.rect)
                            }
                            .buttonStyle(.plain)
                            .id(line.id)
                        }
                    }
                }
                .frame(height: lines.isEmpty ? 0 : 220)
                .onAppear { if let nearest { scroll.scrollTo(nearest.id, anchor: .center) } }
            }
            Button("Cancel") { heardAt = nil }
        }
    }

    private func choose(_ line: SubtitleCue, heardAt time: Double) {
        player.setSubtitleTiming(timing.matching(line: line.startTime, heardAt: time))
        player.show("Subtitles \(PlayerModel.describe(delay: player.subtitles.timing.delay))")
        heardAt = nil
        if !player.isPlaying { player.togglePause() }
    }
}
