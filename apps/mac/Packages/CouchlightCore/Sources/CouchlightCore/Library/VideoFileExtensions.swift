/// The one list of file extensions the scanner treats as video.
public enum VideoFileExtensions {
    public static let builtIn: Set<String> = [
        "mkv", "mp4", "m4v", "mov", "avi", "webm", "ts", "m2ts", "mts", "mpg", "mpeg",
        "vob", "wmv", "asf", "flv", "f4v", "ogv", "ogm", "3gp", "3g2", "rm", "rmvb",
        "divx", "mxf", "dv", "y4m",
    ]

    /// Whether `fileExtension` (without the dot) is a video type, ignoring case.
    /// `added` holds extra lowercase extensions chosen by the user.
    public static func contains(_ fileExtension: String, added: Set<String> = []) -> Bool {
        let normalized = fileExtension.lowercased()
        return builtIn.contains(normalized) || added.contains(normalized)
    }
}
