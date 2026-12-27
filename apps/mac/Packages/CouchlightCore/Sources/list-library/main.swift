import CouchlightCore
import Foundation

// Usage: swift run list-library <folder>...    Reads file and folder names only.
//        swift run list-library -              Reads paths from standard input instead.

var paths: [String] = []
let arguments = CommandLine.arguments.dropFirst()
if arguments.isEmpty {
    print("Usage: swift run list-library <folder>...")
    exit(1)
} else if arguments == ["-"] {
    while let line = readLine() { paths.append(line) }
}
for argument in arguments where argument != "-" {
    let root = URL(filePath: argument).standardizedFileURL
    guard let files = FileManager.default.enumerator(atPath: root.path) else {
        print("Cannot read \(root.path)")
        continue
    }
    for case let path as String in files
    where VideoFileExtensions.contains((path as NSString).pathExtension)
        && !path.split(separator: "/").contains(where: { $0.hasPrefix(".") })
    {
        paths.append(root.lastPathComponent + "/" + path)
    }
}

let library = LibraryGrouper.group(
    paths.sorted().map { LibraryFile(id: $0, name: NameParser.parse($0)) })

func label(_ title: String, _ year: Int?) -> String { title + (year.map { " (\($0))" } ?? "") }

print("\(paths.count) videos: \(library.shows.count) shows, \(library.movies.count) movies\n")
for show in library.shows {
    print("SHOW   \(label(show.title, show.year))")
    for season in show.seasons {
        print(season.number == 0 ? "  Specials" : "  Season \(season.number)")
        for episode in season.episodes {
            let versions = episode.files.count > 1 ? "  [\(episode.files.count) versions]" : ""
            print("    \(episode.number)  \(episode.title ?? "")\(versions)")
        }
        for file in season.unnumbered { print("    ?  \(file)") }
    }
}
for movie in library.movies {
    let versions = movie.files.count > 1 ? "  [\(movie.files.count) versions]" : ""
    print("MOVIE  \(label(movie.title, movie.year))\(versions)")
}
for suggestion in library.suggestions {
    let (a, b) = (suggestion.first, suggestion.second)
    print("SAME?  \(label(a.key, a.year)) and \(label(b.key, b.year))")
}
