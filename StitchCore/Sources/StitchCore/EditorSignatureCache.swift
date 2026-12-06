import Darwin
import Foundation
import os

/// A library's editing sessions share a processor. Limit both the number of sources and
/// their combined row count, and never retain a decoded raster between editing operations.
/// The limits hold one full batch of phone screenshots (about half a megabyte each), so
/// reordering or removing a screenshot never decodes the others again.
final class EditorSignatureCache: Sendable {
    private struct Stamp: Equatable {
        let device: dev_t
        let inode: ino_t
        let bytes: off_t
        let changedSeconds, changedNanoseconds: Int
        let modifiedSeconds, modifiedNanoseconds: Int

        init?(_ url: URL) {
            var info = stat()
            guard url.isFileURL, url.withUnsafeFileSystemRepresentation({ path in
                path.map { fstatat(AT_FDCWD, $0, &info, 0) == 0 } ?? false
            }) else { return nil }
            device = info.st_dev
            inode = info.st_ino
            bytes = info.st_size
            changedSeconds = info.st_ctimespec.tv_sec
            changedNanoseconds = info.st_ctimespec.tv_nsec
            modifiedSeconds = info.st_mtimespec.tv_sec
            modifiedNanoseconds = info.st_mtimespec.tv_nsec
        }
    }

    private struct Entry {
        let input: ScreenshotInput
        let stamp: Stamp
        let rows: RowSignature
    }
    private let entries = OSAllocatedUnfairLock(initialState: [Entry]())

    func signature(for input: ScreenshotInput, make: () throws -> RowSignature) throws -> RowSignature {
        let rowBudget = 96_000, entryLimit = 32
        guard input.size.height <= 32_768, let stamp = Stamp(input.fileURL) else { return try make() }
        if let hit = entries.withLock({ entries -> RowSignature? in
            guard let i = entries.firstIndex(where: { $0.input == input && $0.stamp == stamp }) else { return nil }
            let entry = entries.remove(at: i)
            entries.append(entry)
            return entry.rows
        }) { return hit }
        let rows = try make()
        guard Stamp(input.fileURL) == stamp else { return rows }
        entries.withLock { entries in
            entries.removeAll { $0.input.id == input.id }
            entries.append(Entry(input: input, stamp: stamp, rows: rows))
            while entries.count > entryLimit || entries.reduce(0, { $0 + $1.rows.height }) > rowBudget {
                entries.removeFirst()
            }
        }
        return rows
    }
}
