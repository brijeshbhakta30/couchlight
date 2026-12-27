import CouchlightCore
import SwiftUI

/// Joins a show to another one that is really the same.
struct MergeView: View {
    let show: LibraryOutline.Show
    @State private var library = LibraryModel.shared
    @State private var text = ""
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        let candidates = library.outline.mergeCandidates(for: show)
        let likely = candidates.likely.filter(matches), others = candidates.others.filter(matches)
        VStack(alignment: .leading, spacing: 14) {
            Text("Merge “\(show.name)” with another show").font(.title2.bold())
            Text("All the episodes go to the show you pick, which keeps its name and artwork. Your files are not changed, and you can undo this.")
                .foregroundStyle(theme.mutedText).fixedSize(horizontal: false, vertical: true)
            TextField("Search", text: $text).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    if !likely.isEmpty {
                        Text("Probably the same show").font(.headline)
                        ForEach(likely, content: row)
                        if !others.isEmpty { Text("Other shows").font(.headline).padding(.top, 10) }
                    }
                    ForEach(others, content: row)
                }
            }
            .overlay {
                if likely.isEmpty, others.isEmpty { Text("No other shows").foregroundStyle(theme.mutedText) }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .foregroundStyle(theme.text)
        .padding(24)
        .frame(width: 520, height: 520)
        .background(theme.background)
    }

    private func matches(_ show: LibraryOutline.Show) -> Bool {
        text.isEmpty || show.name.localizedStandardContains(text)
    }

    private func row(_ other: LibraryOutline.Show) -> some View {
        Button {
            library.merge(show, into: other)
            dismiss()
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(other.name).font(.headline)
                    Text(details(other)).font(.callout).foregroundStyle(theme.mutedText)
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(theme.surface, in: .rect(cornerRadius: 8))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityHint("Merges \(show.name) into this show")
    }

    private func details(_ show: LibraryOutline.Show) -> String {
        let year = LibraryOutline.Title.show(show).year.map { ["\($0)"] } ?? []
        return (year + [show.seasons.map(\.name).formatted(.list(type: .and))]).joined(separator: " · ")
    }
}

/// Moves some of a show's files to a show of their own.
struct SplitView: View {
    let show: LibraryOutline.Show
    @State private var title = ""
    @State private var chosen: Set<String> = []
    @State private var problem: String?
    @State private var isWorking = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Split “\(show.name)”").font(.title2.bold())
            Text("Choose what belongs to another show, and type its name. Your files are not changed, and you can undo this.")
                .foregroundStyle(theme.mutedText).fixedSize(horizontal: false, vertical: true)
            TextField("Name of the other show", text: $title).textFieldStyle(.roundedBorder)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(show.seasons) { season in
                        let files = Self.files(season)
                        Toggle(season.name, isOn: all(files)).font(.headline).padding(.top, 6)
                        ForEach(files, id: \.rowID) { file in
                            Toggle(file.name, isOn: all([file])).lineLimit(1).truncationMode(.middle)
                                .padding(.leading, 20)
                        }
                    }
                }
                .toggleStyle(.checkbox)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            if let problem { Label(problem, systemImage: "exclamationmark.triangle") }
            HStack {
                if isWorking { ProgressView().controlSize(.small) }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Split", action: split).keyboardShortcut(.defaultAction)
                    .disabled(title.isEmpty || chosen.isEmpty || isWorking)
            }
        }
        .foregroundStyle(theme.text)
        .padding(24)
        .frame(width: 560, height: 560)
        .background(theme.background)
    }

    private static func files(_ season: LibraryOutline.Season) -> [MediaFile] {
        // A double episode is one file.
        var seen: Set<String> = []
        return (season.episodes.flatMap(\.files) + season.unnumbered).filter { seen.insert($0.rowID).inserted }
    }

    private func all(_ files: [MediaFile]) -> Binding<Bool> {
        let ids = Set(files.map(\.rowID))
        return Binding(
            get: { ids.isSubset(of: chosen) },
            set: { if $0 { chosen.formUnion(ids) } else { chosen.subtract(ids) } })
    }

    private func split() {
        isWorking = true
        Task {
            problem = await LibraryModel.shared.split(
                show.files.filter { chosen.contains($0.rowID) }, from: show, to: title)
            isWorking = false
            if problem == nil { dismiss() }
        }
    }
}

/// The parts of a show's right-click menu that change what belongs to it.
struct GroupingMenu: View {
    let show: LibraryOutline.Show

    var body: some View {
        let library = LibraryModel.shared
        Button("Merge With…") { LibraryNavigator.shared.merging = show }
            .disabled(library.outline.shows.count < 2)
        Button("Split…") { LibraryNavigator.shared.splitting = show }
        if show.parts.count > 1 {
            Menu("Undo Merge") {
                ForEach(show.parts.dropFirst(), id: \.self) { part in
                    Button("Take Out “\(part.title)”") { library.separate(part) }
                }
            }
        }
        if !show.movedFiles.isEmpty {
            Button("Undo Split") { library.undoSplit(show) }
        }
    }
}
