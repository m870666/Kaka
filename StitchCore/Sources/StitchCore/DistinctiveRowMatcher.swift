import Foundation

extension OverlapMatcher {
    /// Each vote is a whole, textured RGB row that occurs exactly once in each image.
    /// The same check works on a narrow native-resolution probe and on the full originals.
    func distinctiveRelation(allowAbove: Bool) -> PairFinding? {
        if let finding = uniqueRowRelation(allowAbove: allowAbove) { return finding }
        return shortSequenceRelation(allowAbove: allowAbove)
    }

    private func uniqueRowRelation(allowAbove: Bool) -> PairFinding? {
        var votes: [Int: Int] = [:]
        for (hash, a) in first.uniqueRows {
            guard let b = second.uniqueRows[hash], a != b, allowAbove || a > b else { continue }
            votes[a - b, default: 0] += 1
        }
        guard !votes.isEmpty else { return nil }
        var complete: [(Int, OverlapEvaluation)] = []
        var partial: [(Int, OverlapEvaluation)] = []
        // A single rare row can locate a one-pixel overlap. Test those offsets too, even
        // when repeated cards elsewhere in the screenshots cast more votes.
        offsets: for (delta, count) in votes {
            let below = delta > 0
            let upper = below ? first : second, lower = below ? second : first
            let offset = abs(delta)
            guard let body = exactBody(delta: delta) else { continue }
            let head = body.lowerBound, tail = body.upperBound
            // Avoid a full scan for an incidental shared icon in a large overlap.
            guard count >= 4 || body.count <= 256 else { continue }
            let safeHead = max(head, offset + lower.height / 12)
            let safeTail = min(tail, upper.height - upper.height / 12)
            var start = head
            var safeMatches = 0, safeAnchors = 0, totalAnchors = 0
            var firstAnchor = tail, lastAnchor = head
            var firstWideAnchor = tail, lastWideAnchor = head
            var lastStableRun: Range<Int>?
            var whollyEqual = true
            // One stretch of rows that differ, with agreement on both sides of it.
            var firstChange = tail, lastChange = head
            var anchorsAbove = 0, wideAbove = false, texturedBelow = 0
            func finishRun(_ end: Int) {
                guard safeAnchors > 0, safeMatches >= 12 else { return }
                lastStableRun = max(start, safeHead)..<min(end, safeTail)
            }
            for y in head..<tail {
                let j = y - offset
                let hash = upper.hashes[y]
                guard hash == lower.hashes[j] else {
                    whollyEqual = false
                    firstChange = min(firstChange, y)
                    lastChange = y
                    texturedBelow = 0
                    finishRun(y)
                    start = y + 1
                    safeMatches = 0
                    safeAnchors = 0
                    continue
                }
                let inside = y >= safeHead && y < safeTail
                if !whollyEqual, !upper.isBlank(y) { texturedBelow += 1 }
                if inside && !upper.isBlank(y) { safeMatches += 1 }
                if upper.uniqueRows[hash] == y, lower.uniqueRows[hash] == j {
                    if inside { safeAnchors += 1 }
                    totalAnchors += 1
                    if whollyEqual {
                        anchorsAbove += 1
                        if upper.wideDetail[y] { wideAbove = true }
                    }
                    firstAnchor = min(firstAnchor, y)
                    lastAnchor = y
                    if upper.wideDetail[y] {
                        firstWideAnchor = min(firstWideAnchor, y)
                        lastWideAnchor = y
                    }
                }
            }
            finishRun(tail)
            // A bar floating over the page near the bottom of the upper screenshot (a glass
            // toolbar, a tab bar, a round button) hides one stretch of rows. The page shows
            // again below it, so the rows agree above the bar and resume agreeing after it.
            // Cutting above the bar keeps it out of the result.
            let floatingBar = !whollyEqual && wideAbove && firstChange > head
                && firstChange >= upper.height * 3 / 5 && lastChange - firstChange < upper.height / 8
                && texturedBelow >= 6
            let safe: Range<Int>
            if floatingBar {
                safe = head..<firstChange
            } else if whollyEqual {
                // An avatar, an icon or a short reply recurs from one post to the next, and
                // its rows are unique within each screenshot. Only a row with detail across
                // the screen says where the page is.
                guard lastWideAnchor >= firstWideAnchor else { continue }
                safe = head..<tail
            } else {
                if count < 12 { continue }
                // Repeated bubble corners can vote across dozens of rows. Over a change,
                // require separated anchors with detail spread across the screen as well.
                let hi = min(tail, upper.height - upper.height / 10)
                guard totalAnchors >= 12, lastAnchor - firstAnchor >= max(48, (tail - head) / 6),
                      lastWideAnchor - firstWideAnchor >= max(24, body.count / 12),
                      let run = lastStableRun, safeHead < hi,
                      changesAreLocalized(in: safeHead..<hi, upper: upper, lower: lower, offset: offset)
                else { continue }
                safe = run
            }
            let seam = Self.preferredSeam(in: safe) { upper.isBlank($0) && lower.isBlank($0 - offset) }
            let match = OverlapEvaluation(offset: offset, evidence: floatingBar ? anchorsAbove : totalAnchors, segment: safe,
                                          seam: seam, seamRange: safe.lowerBound...(safe.upperBound - 1),
                                          coversOverlap: true, disagreement: 0, disagreementRuns: 0)
            if whollyEqual || floatingBar { complete.append((delta, match)) }
            else { partial.append((delta, match)) }
        }
        let candidates = complete.isEmpty ? partial : complete
        guard let best = candidates.max(by: { $0.1.evidence < $1.1.evidence }) else { return nil }
        guard !candidates.contains(where: { $0.0 != best.0 && $0.1.evidence * 2 >= best.1.evidence }) else {
            var shown: [OverlapEvaluation] = candidates.compactMap { $0.0 > 0 ? $0.1 : nil }
            shown.sort { a, b in
                if a.evidence == b.evidence { return a.offset < b.offset }
                return a.evidence > b.evidence
            }
            return .unresolved(.ambiguousMatch, candidates: Array(shown.prefix(5)))
        }
        return best.0 > 0 ? .below(best.1) : .above(best.1)
    }

    /// Secondary witnesses can nominate a short exact overlap, never a crop around a
    /// changed region. A sequence must be wholly inside the verified scrolling body.
    private func shortSequenceRelation(allowAbove: Bool) -> PairFinding? {
        var steps: [Int: [Int]] = [:], triples: [Int: [Range<Int>]] = [:]
        for (key, a) in first.uniqueSteps {
            guard let b = second.uniqueSteps[key], a != b, allowAbove || a > b else { continue }
            steps[a - b, default: []].append(max(a, b))
        }
        for (key, a) in first.uniqueTriples {
            guard let b = second.uniqueTriples[key], a.count == b.count else { continue }
            let delta = a.lowerBound - b.lowerBound
            guard delta != 0, allowAbove || delta > 0 else { continue }
            triples[delta, default: []].append(delta > 0 ? a : b)
        }
        var best: (delta: Int, match: OverlapEvaluation)?
        for delta in Set(steps.keys).union(triples.keys) {
            guard let body = exactBody(delta: delta), body.count <= 256 else { continue }
            let upper = delta > 0 ? first : second, lower = delta > 0 ? second : first
            let offset = abs(delta)
            // Both rows of each step, or all three transitions of a sequence, must
            // be visible. A clipped edge cannot make a single thick line distinctive.
            let stepCount = steps[delta, default: []].filter { body.contains($0) && body.contains($0 + 1) }.count
            let tripleCount = triples[delta, default: []].filter {
                $0.lowerBound >= body.lowerBound && $0.upperBound <= body.upperBound
            }.count
            guard stepCount >= 2 || tripleCount > 0,
                  body.contains(where: { upper.wideDetail[$0] }),
                  body.allSatisfy({ upper.hashes[$0] == lower.hashes[$0 - offset] }) else { continue }
            if best != nil { return .unresolved(.ambiguousMatch, candidates: []) }
            let seam = Self.preferredSeam(in: body) { upper.isBlank($0) && lower.isBlank($0 - offset) }
            best = (delta, OverlapEvaluation(offset: offset, evidence: max(stepCount, tripleCount), segment: body,
                        seam: seam, seamRange: body.lowerBound...(body.upperBound - 1),
                        coversOverlap: true, disagreement: 0, disagreementRuns: 0))
        }
        guard let best else { return nil }
        return best.delta > 0 ? .below(best.match) : .above(best.match)
    }

    private func exactBody(delta: Int) -> Range<Int>? {
        let upper = delta > 0 ? first : second, lower = delta > 0 ? second : first
        let a = delta > 0 ? requestedFirstMask : requestedSecondMask
        let b = delta > 0 ? requestedSecondMask : requestedFirstMask
        let offset = abs(delta)
        var head = max(a.top, offset + max(b.top, stationary.top))
        var tail = min(upper.height - max(a.bottom, stationary.bottom), offset + lower.height - b.bottom)
        // A bar that only starts below a see-through status bar, or ends above the home indicator.
        let statusRows = Self.statusZone(lower.height), homeRows = Self.homeZone(upper.height)
        if reach.top > statusRows { head = max(head, offset + reach.top) }
        if reach.bottom > homeRows { tail = min(tail, upper.height - reach.bottom) }
        guard head < tail else { return nil }
        // Under the lower screenshot's clock and the upper one's home indicator, a row that
        // differs is the overlay, not the page. Keep the rows on the page's side of it.
        let statusEnd = min(tail, offset + statusRows)
        if head < statusEnd, let overlay = (head..<statusEnd).last(where: { upper.hashes[$0] != lower.hashes[$0 - offset] }) {
            head = overlay + 1
        }
        let homeStart = max(head, upper.height - homeRows)
        if homeStart < tail, let overlay = (homeStart..<tail).first(where: { upper.hashes[$0] != lower.hashes[$0 - offset] }) {
            tail = overlay
        }
        guard head < tail else { return nil }
        if tail - head <= 256 {
            let trim = min(10, (tail - head) / 5)
            if stationary.top > 0, head == offset + stationary.top {
                let limit = head + trim
                while head < limit, upper.hashes[head] != lower.hashes[head - offset],
                      upper.shadowRow(head, matches: lower, at: head - offset) { head += 1 }
            }
            if stationary.bottom > 0, tail == upper.height - stationary.bottom {
                let limit = tail - trim
                while tail > limit, upper.hashes[tail - 1] != lower.hashes[tail - 1 - offset],
                      upper.shadowRow(tail - 1, matches: lower, at: tail - 1 - offset) { tail -= 1 }
            }
        }
        return head..<tail
    }

    /// Stop at the first scrolling row. Looking for the *last* similar row can otherwise
    /// mask the entire overlap when a chat bubble or list item resembles the navigation bar.
    static func stationaryEdges(_ first: RowSignature, _ second: RowSignature, inferred: (top: Int, bottom: Int),
                                throughDeviceZones: Bool = false) -> (top: Int, bottom: Int) {
        let height = min(first.height, second.height)
        let limit = height / 2
        func length(bottom: Bool) -> Int {
            // Small clock or battery changes can interrupt an otherwise stationary bar.
            let status = bottom ? min(inferred.bottom, height / 50) : min(inferred.top, height * 3 / 40)
            // The clock and the home indicator can also sit on scrolling content, where no
            // row repeats; a bar may still begin right after them.
            let zone = throughDeviceZones ? (bottom ? homeZone(height) : statusZone(height)) : 0
            for k in 0..<limit {
                let a = bottom ? first.height - k - 1 : k
                let b = bottom ? second.height - k - 1 : k
                if k < zone { continue }
                if first.chromeRow(a, matches: second, at: b) { continue }
                if k < status && first.similarSamples(a, to: second, at: b, allowedOutliers: 8) { continue }
                if k < (bottom ? inferred.bottom : inferred.top), first.isBlank(a), second.isBlank(b),
                   first.shadowRow(a, matches: second, at: b) { continue }
                return k
            }
            return limit
        }
        return (length(bottom: false), length(bottom: true))
    }

    /// An animated card and floating bars affect bounded regions. Similar-looking list
    /// items disagree again at every title or icon, even when their layout lines up.
    private func changesAreLocalized(in body: Range<Int>, upper: RowSignature, lower: RowSignature, offset: Int) -> Bool {
        let window = min(24, max(8, body.count / 48))
        var blocks = 0, stableRows = 0, longestStable = 0
        var changing = false, opensChanged = false
        for start in stride(from: body.lowerBound, to: body.upperBound, by: window) {
            let end = min(start + window, body.upperBound)
            var different = 0, sharedDetail = 0
            for y in stride(from: start, to: end, by: 2) {
                if !upper.similarSamples(y, to: lower, at: y - offset) { different += 1 }
                else if !upper.isBlank(y), !lower.isBlank(y - offset) { sharedDetail += 1 }
            }
            if different * 8 > end - start {
                if !changing {
                    blocks += 1
                    if start == body.lowerBound { opensChanged = true }
                }
                // A second change is only acceptable as the other end of the overlap.
                if blocks > 2 || (blocks == 2 && !opensChanged) { return false }
                changing = true
                stableRows = 0
            } else {
                if sharedDetail >= 2 { changing = false }
                stableRows += end - start
                longestStable = max(longestStable, stableRows)
            }
        }
        // Two changes: one runs in from the top (the lower screenshot's bars or pinned
        // content) and one runs out at the bottom (the upper screenshot's floating bar).
        // A change with agreement on both sides, next to another one, is the page itself.
        if blocks == 2 && !changing { return false }
        return longestStable >= max(48, body.count / 8)
    }
}
