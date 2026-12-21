import Foundation

/// What a `ClaudeThreadCopy` wrote into the target home, kept so a switch that fails afterwards
/// can put that home back as it found it.
///
/// A file the copy extended was a start of the source's, checked byte for byte before the write,
/// so cutting it back to its old length restores it. The only file it replaces outright is a
/// subagent's `meta.json`, a few hundred bytes, which is kept here whole.
extension ClaudeThreadCopy {
    public struct Changes: Sendable, Equatable {
        enum Write: Sendable, Equatable {
            case created(URL)
            case extended(URL, originalSize: Int)
            case rewritten(URL, original: Data)
        }

        var writes: [Write] = []
        /// Outermost first, which is the order they were made in.
        var createdFolders: [URL] = []

        public var isEmpty: Bool { writes.isEmpty && createdFolders.isEmpty }

        /// Removes every file and folder the copy created, cuts every file it extended back to its
        /// old length and writes back every file it replaced. It carries on past a step that fails,
        /// so one stuck file does not leave the rest behind, and throws the first failure at the end.
        public func undo() throws {
            var firstFailure: Error?
            for write in writes.reversed() {
                do {
                    try Self.takeBack(write)
                } catch {
                    firstFailure = firstFailure ?? error
                }
            }
            for folder in createdFolders.reversed() where Self.isEmptyFolder(folder) {
                do {
                    try FileManager.default.removeItem(at: folder)
                } catch {
                    firstFailure = firstFailure ?? error
                }
            }
            if let firstFailure { throw firstFailure }
        }

        /// Creates `folder` and whichever of its parents are missing, remembering each one made.
        mutating func makeFolder(_ folder: URL) throws {
            var missing: [URL] = []
            var cursor = folder
            while !FileManager.default.fileExists(atPath: cursor.path) {
                missing.append(cursor)
                cursor = cursor.deletingLastPathComponent()
            }
            for made in missing.reversed() {
                try FileManager.default.createDirectory(
                    at: made, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
                )
                createdFolders.append(made)
            }
        }

        private static func takeBack(_ write: Write) throws {
            switch write {
            case .created(let file):
                try FileManager.default.removeItem(at: file)
            case .extended(let file, let originalSize):
                let handle = try FileHandle(forWritingTo: file)
                defer { try? handle.close() }
                try handle.truncate(atOffset: UInt64(originalSize))
            case .rewritten(let file, let original):
                try original.write(to: file, options: .atomic)
            }
        }

        /// A folder something else wrote into since is left alone, along with what is in it.
        private static func isEmptyFolder(_ folder: URL) -> Bool {
            (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty ?? false
        }
    }
}
