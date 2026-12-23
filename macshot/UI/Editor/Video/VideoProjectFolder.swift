import Foundation

/// The folder of a project: its file, the copies of what was added to the video,
/// and, for a take, the recording itself.
enum VideoProjectFolder {
    /// Whether a file there is an edit. A take can have one for each of its
    /// movies, and someone may have copied one.
    nonisolated static func isProject(_ name: String) -> Bool {
        let name = name.lowercased()
        return name.contains(".project") && name.hasSuffix(".json")
    }

    // MARK: Copies of imported files

    /// What Studio calls a copy it makes. Not a voiceover: there is no other copy
    /// of one.
    private static let copyName = "^(overlay|insert|sound|background|look)-[0-9A-F]{8}(?=\\.[^.]+$)"

    /// The copies no edit uses. A file that is deleted from the edit, or replaced,
    /// stays while the editor is open, because undo can bring it back. After that
    /// nothing can.
    /// - Parameters:
    ///   - names: Everything in the folder.
    ///   - projects: What each edit there contains, nil for one that couldn't be
    ///     read. Any copy may be in use unless all of them can be.
    static func unusedCopies(among names: [String], projects: [Data?]) -> [String] {
        let edits = projects.compactMap { $0 }
        guard !edits.isEmpty, edits.count == projects.count, edits.allSatisfy({ VideoProject.decode($0) != nil }) else { return [] }
        return names.filter { file in
            guard let name = file.range(of: copyName, options: .regularExpression).map({ String(file[$0]) }) else { return false }
            // Anywhere in an edit: a newer version may use it for something unknown here.
            return !edits.contains { $0.range(of: Data(name.utf8)) != nil } && !names.contains(name + ".project.json")
        }
    }

    /// Deletes the copies no edit uses. Only for a folder whose edit is saved and
    /// whose files nothing works with any more.
    static func removeUnusedCopies(in folder: URL) {
        let files = FileManager.default
        guard let names = try? files.contentsOfDirectory(atPath: folder.path) else { return }
        let projects = names.filter(isProject).map { try? Data(contentsOf: folder.appendingPathComponent($0)) }
        for copy in unusedCopies(among: names, projects: projects).map({ folder.appendingPathComponent($0) })
        where (try? files.attributesOfItem(atPath: copy.path))?[.type] as? FileAttributeType == .typeRegular {
            try? files.removeItem(at: copy)
        }
    }

    // MARK: An edit that can't be used

    /// A free name for the edit at `url` when this one can't use it: it couldn't be
    /// read, or is for a video of another length. Nil when none is there.
    static func placeAside(for url: URL) -> URL? {
        let exists = { (url: URL) in FileManager.default.fileExists(atPath: url.path) }, name = url.deletingPathExtension()
        guard exists(url) else { return nil }
        return (1...99).lazy.map { name.appendingPathExtension($0 == 1 ? "old.json" : "old \($0).json") }.first { !exists($0) }
    }
}
