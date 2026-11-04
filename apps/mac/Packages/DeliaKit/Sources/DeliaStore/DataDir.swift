// The app's data folder: `~/Library/Application Support/<identifier>` (design 6.3).

import Foundation

public struct DataDir: Sendable {
    public let root: URL

    private init(root: URL) {
        self.root = root
    }

    /// `~/Library/Application Support/<identifier>`, created. The app passes the identifier from
    /// `shared/config/app.json`, which it bundles.
    public static func system(identifier: String) throws -> DataDir {
        try system(identifier: identifier, under: .applicationSupportDirectory)
    }

    static func system(identifier: String, under base: URL) throws -> DataDir {
        let dir = try at(base.appending(path: identifier, directoryHint: .isDirectory))
        // The temp files of a setup-state write cut short by a kill.
        removeStaleTemps(in: dir.root)
        return dir
    }

    /// A data folder at `root`, created. For tests.
    public static func at(_ root: URL) throws -> DataDir {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return DataDir(root: root)
    }
}
