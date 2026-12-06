import Foundation

/// Slow reference checks for the evaluation tool. They never decide a stitch.
package enum MatchDiagnostics {
    package struct Reference: Sendable, Equatable {
        /// Signed displacement of the second screenshot's origin in the first one's rows.
        package let offset: Int
        /// Textured rows in the longest uninterrupted stretch of identical rows at `offset`.
        package let support: Int
        /// The longest such stretch at any displacement more than six rows away.
        package let runnerUp: Int
        /// Rows of the overlap, textured in either screenshot, whose pixels differ.
        package let conflicts: Int
        package let overlap: Int

        /// A long identical stretch, and no other displacement that comes close.
        package var isConfident: Bool { support >= 24 && support >= 3 * max(1, runnerUp) }
    }

    /// Tries every vertical relation that shares textured rows between two lossless screenshots.
    ///
    /// The true relation agrees over one long uninterrupted stretch. Look-alike content at
    /// another displacement agrees in pieces, however many rows it shares in total.
    package static func exhaustive(_ first: ScreenshotInput, _ second: ScreenshotInput) throws -> Reference? {
        let engine = StitchEngine()
        let a = try RowSignature(engine.read(first)), b = try RowSignature(engine.read(second))
        guard a.width == b.width else { return nil }
        var index: [UInt64: [Int32]] = [:]
        for y in 0..<a.height where !a.isBlank(y) { index[a.hashes[y], default: []].append(Int32(y)) }
        var votes: [Int: Int] = [:]
        for j in 0..<b.height where !b.isBlank(j) {
            guard let rows = index[b.hashes[j]] else { continue }
            for y in rows where Int(y) != j { votes[Int(y) - j, default: 0] += 1 }
        }
        func stretch(_ offset: Int) -> (rows: Int, conflicts: Int, overlap: Int) {
            let start = max(0, offset), end = min(a.height, offset + b.height)
            var longest = 0, run = 0, conflicts = 0
            for y in start..<end {
                if a.hashes[y] == b.hashes[y - offset] {
                    if !a.isBlank(y) { run += 1; longest = max(longest, run) }
                } else {
                    run = 0
                    if !(a.isBlank(y) && b.isBlank(y - offset)) { conflicts += 1 }
                }
            }
            return (longest, conflicts, max(0, end - start))
        }
        // Ties go to the smaller scroll, so the result does not depend on dictionary order.
        let candidates = votes.sorted { ($0.value, -abs($0.key), $0.key) > ($1.value, -abs($1.key), $1.key) }
            .prefix(64).map { (offset: $0.key, found: stretch($0.key)) }
        guard let best = candidates.max(by: {
            ($0.found.rows, -abs($0.offset), $0.offset) < ($1.found.rows, -abs($1.offset), $1.offset)
        }) else { return nil }
        let runnerUp = candidates.filter { abs($0.offset - best.offset) > 6 }.map(\.found.rows).max() ?? 0
        return Reference(offset: best.offset, support: best.found.rows, runnerUp: runnerUp,
                         conflicts: best.found.conflicts, overlap: best.found.overlap)
    }
}
