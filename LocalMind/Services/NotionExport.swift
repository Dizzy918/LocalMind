import Foundation

/// What Notion's export needs beyond any other archive: every file's name
/// ends in the page's ID, links lead to those names, and each database is
/// there twice.
nonisolated enum NotionExport {
    private static let id = "[0-9a-f]{32}"

    /// "Trips 0f3c…/Rome 91ab….md" is "Trips/Rome.md", and
    /// "Costs 0f3c…_all.csv" is "Costs.csv".
    static func shown(_ path: String) -> String {
        path.replacingOccurrences(of: " \(id)(_all)?(?=[./]|$)", with: "", options: .regularExpression)
    }

    /// A database is in "Expenses 0f3c….csv" as the page shows it, and whole
    /// in "Expenses 0f3c…_all.csv". With both, everything was spent twice.
    static func leavingOutViews<File>(_ files: [File], path: (File) -> String) -> [File] {
        let whole = Set(files.map(path).filter { $0.hasSuffix("_all.csv") })
        guard !whole.isEmpty else { return files }
        return files.filter { file in
            let name = path(file)
            return name.range(of: " \(id)\\.csv$", options: .regularExpression) == nil || !whole.contains(name.dropLast(4) + "_all.csv")
        }
    }

    /// [Rome](Trips%200f3c…/Rome%2091ab….md) is a page of the export: its
    /// name is enough.
    static func withoutPageLinks(_ text: String) -> String {
        guard text.contains("%20") else { return text }
        return text.replacingOccurrences(
            of: "\\[([^\\]\\n]+)\\]\\((?!https?:)[^()\\s]*%20\(id)[^()\\s]*\\)", with: "$1", options: .regularExpression
        )
    }
}
