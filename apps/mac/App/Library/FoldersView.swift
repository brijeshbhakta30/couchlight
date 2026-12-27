import CouchlightCore
import SwiftUI

/// The folders in the library, to add and remove.
struct FoldersView: View {
    @State private var library = LibraryModel.shared
    @State private var folderToRemove: LibraryFolder?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Library Folders").font(.title2.bold())
            ScrollView {
                VStack(spacing: 8) { ForEach(library.outline.folders, id: \.rowID) { row($0) } }
            }
            HStack {
                Button("Add Folder…") { library.chooseFolder() }
                Button("Rescan") { library.rescan() }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .foregroundStyle(theme.text)
        .padding(24)
        .frame(width: 520, height: 380)
        .background(theme.background)
        .modifier(LibraryAlert())
        .confirmationDialog(
            "Remove “\(folderToRemove?.name ?? "")” from the library?",
            isPresented: Binding(get: { folderToRemove != nil }, set: { if !$0 { folderToRemove = nil } }),
            presenting: folderToRemove
        ) { folder in
            Button("Remove", role: .destructive) { library.remove(folder) }
        } message: { _ in
            Text("The files stay where they are, and your watch history is kept.")
        }
    }

    private func row(_ folder: LibraryFolder) -> some View {
        HStack {
            Image(systemName: folder.isAvailable ? "folder" : "externaldrive.badge.xmark")
                .foregroundStyle(theme.accent)
                .accessibilityHidden(true)
            VStack(alignment: .leading) {
                Text(folder.name)
                Text(folder.isAvailable ? folder.lastPath : "Not connected")
                    .font(.caption).foregroundStyle(theme.mutedText)
                    .lineLimit(1).truncationMode(.middle)
            }
            Spacer()
            Button("Remove") { folderToRemove = folder }
        }
        .padding(12)
        .background(theme.surface, in: .rect(cornerRadius: 8))
    }
}
