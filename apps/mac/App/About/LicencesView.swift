import SwiftUI

/// The open source software in the app, as its licences ask.
struct LicencesView: View {
    private struct Item: Identifiable {
        let name: String
        let use: String
        let licence: String
        let source: String
        /// The names of the text files in the app that hold the licence.
        let texts: [String]
        var id: String { name }
    }

    // The versions must match project.yml and Package.resolved. `Scripts/check-licences.sh` compares them.
    private static let items = [
        Item(
            name: AppInfo.displayName, use: "This app", licence: "MIT",
            source: "https://github.com/brijeshbhakta30/couchlight", texts: ["App"]),
        Item(
            name: "AetherEngine 7.87.0", use: "Plays the videos", licence: "LGPL 3.0 with an exception",
            source: "https://github.com/superuser404notfound/AetherEngine/tree/7.87.0",
            texts: ["AetherEngine", "GPL-3.0"]),
        Item(
            name: "FFmpeg 9.1", use: "Reads and decodes videos. In separate frameworks, so you can replace it with your own build.",
            licence: "LGPL 2.1 or later",
            source: "https://github.com/superuser404notfound/FFmpegBuild/tree/4.4.0", texts: ["FFmpeg"]),
        Item(
            name: "dav1d 1.5.5", use: "Decodes AV1", licence: "BSD 2-Clause",
            source: "https://code.videolan.org/videolan/dav1d", texts: ["dav1d"]),
        Item(
            name: "zimg", use: "Converts colours", licence: "WTFPL",
            source: "https://github.com/sekrit-twc/zimg", texts: ["zimg"]),
        Item(
            name: "libzvbi", use: "Reads teletext subtitles. In a separate framework, like FFmpeg.",
            licence: "LGPL 2.0 or later, with one part under MIT",
            source: "https://github.com/superuser404notfound/FFmpegBuild/tree/4.4.0", texts: ["libzvbi", "FFmpeg"]),
        Item(
            name: "libdovi 2.3.0", use: "Reads Dolby Vision", licence: "MIT",
            source: "https://github.com/quietvoid/dovi_tool", texts: ["libdovi"]),
        Item(
            name: "Anime4K", use: "Part of AetherEngine", licence: "MIT",
            source: "https://github.com/bloc97/Anime4K", texts: ["Anime4K"]),
        Item(
            name: "GRDB 7.12.1", use: "Stores the library", licence: "MIT",
            source: "https://github.com/groue/GRDB.swift/tree/v7.12.1", texts: ["GRDB"]),
    ]

    @State private var shown: Item.ID?
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Open source software").font(.title2.bold())
            HStack(spacing: 14) {
                List(Self.items, selection: $shown) { item in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name).font(.headline)
                        Text(item.licence).font(.caption).foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                }
                .frame(width: 220)
                if let item = Self.items.first(where: { $0.id == shown }) { details(item) }
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 760, height: 520)
        .onAppear { shown = Self.items.first?.id }
    }

    private func details(_ item: Item) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(item.use).fixedSize(horizontal: false, vertical: true)
            if let source = URL(string: item.source) { Link("Source code", destination: source) }
            ScrollView {
                Text(item.texts.map(Self.text).joined(separator: "\n\n\n"))
                    .font(.system(.caption, design: .monospaced))
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(8)
            }
            .id(item.id)
            .background(.background.secondary, in: .rect(cornerRadius: 6))
        }
    }

    private static func text(_ name: String) -> String {
        Bundle.main.url(forResource: name, withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "The text of this licence is missing."
    }
}
