import Foundation

public struct StitchEngine: Sendable {
    private let signatureCache: EditorSignatureCache?
    public init() { signatureCache = nil }
    package init(reusingEditorSignatures: Bool) {
        signatureCache = reusingEditorSignatures ? EditorSignatureCache() : nil
    }

    private func signature(for input: ScreenshotInput) throws -> RowSignature {
        try Task.checkCancellation()
        if let signatureCache {
            return try signatureCache.signature(for: input) { try RowSignature(read(input)) }
        }
        return try RowSignature(read(input))
    }

    /// Finds how the screenshots fit together.
    ///
    /// With `autoOrder`, screenshots that were picked or taken out of document order (for
    /// example while scrolling up through a chat) are put back in order, and screenshots of
    /// the same screen are skipped. Pair problems stay repairable through manual adjustment;
    /// `issues` is reserved for failures that concern the whole batch.
    public func analyze(_ inputs: [ScreenshotInput], exclusions: [UUID: MatchExclusion] = [:],
                        autoOrder: Bool = true, progress: ProgressHandler? = nil) async throws -> StitchAnalysis {
        try Task.checkCancellation()
        guard inputs.count >= 2 else { throw StitchFailure(.insufficientImages) }
        guard inputs.count <= 60 else { throw StitchFailure(.inputLimitExceeded) }
        guard Set(inputs.map(\.id)).count == inputs.count else {
            throw StitchFailure(.invalidImage, detail: "Source identifiers must be unique.")
        }
        let steps = inputs.count * 2 - 1
        let concurrency = inputs.allSatisfy { $0.size.allowsParallelDecode } ? 2 : 1
        let results = await boundedSettledResults(count: inputs.count, concurrency: concurrency, onCompletion: { done in
            progress?(ProcessingProgress(stage: .analyzing, completed: done, total: steps))
        }) { index in
            Result { try autoreleasepool { try signature(for: inputs[index]) } }
        }
        let signatures = try results.map { try $0.get() }

        var order = Array(inputs.indices)
        var adjacent: [PairFinding] = []
        if autoOrder, Set(signatures.map(\.width)).count == 1 {
            var ascending = true, descending = true
            for i in 1..<inputs.count {
                try Task.checkCancellation()
                let finding = matcher(i - 1, i, inputs, signatures, exclusions).relate(allowAbove: true)
                adjacent.append(finding)
                switch finding {
                case .below: descending = false
                case .above: ascending = false
                case .duplicate: break
                case .unresolved: ascending = false; descending = false
                }
            }
            if !ascending && descending {
                // Reverse positions, preserving selection order within each duplicate run.
                var end = inputs.count
                order.removeAll(keepingCapacity: true)
                for i in adjacent.indices.reversed() {
                    if case .duplicate = adjacent[i] { continue }
                    order.append(contentsOf: (i + 1)..<end)
                    end = i + 1
                }
                order.append(contentsOf: 0..<end)
            } else if !ascending {
                order = try orderByContent(signatures, inputs, exclusions, adjacent: adjacent)
            }
        }

        var kept = [order[0]]
        var skipped: [UUID] = []
        var assessments: [PairAssessment] = []
        var previousLossy: LossyFrame?
        for (step, index) in order.dropFirst().enumerated() {
            try Task.checkCancellation()
            let previous = kept[kept.count - 1]
            let pairIndex = kept.count - 1
            let exact: PairFinding?
            if !adjacent.isEmpty, index == previous + 1 { exact = adjacent[previous] }
            else if !adjacent.isEmpty, previous == index + 1 {
                switch adjacent[index] {
                case .above(let match): exact = .below(match)
                case .below(let match): exact = .above(match)
                case .duplicate: exact = .duplicate
                case .unresolved: exact = nil // Repair candidates are directional.
                }
            } else { exact = nil }
            let (finding, matcher) = try relateFully(previous, index, inputs: inputs, signatures: signatures,
                                                     exclusions: exclusions, exactFinding: exact, previousLossy: &previousLossy)
            progress?(ProcessingProgress(stage: .analyzing, completed: inputs.count + step + 1, total: steps))
            let first = inputs[previous], second = inputs[index]
            switch finding {
            case .duplicate:
                skipped.append(second.id)
                continue
            case .below(let evaluation):
                let confidence = min(1, Double(evaluation.evidence) / Double(4 * matcher.minimumEvidence))
                assessments.append(PairAssessment(
                    firstID: first.id, secondID: second.id,
                    alignment: PairAlignment(offsetY: evaluation.offset, seamY: evaluation.seam, confidence: confidence),
                    candidates: [AlignmentCandidate(offsetY: evaluation.offset, score: confidence)],
                    seamRange: evaluation.seamRange))
            case .above:
                assessments.append(PairAssessment(
                    firstID: first.id, secondID: second.id, alignment: nil,
                    issue: StitchIssue(code: .reversedOrder, pairIndex: pairIndex,
                                       detail: "The second screenshot belongs above the first."),
                    joinHint: matcher.directJoin()))
            case .unresolved(let code, let candidates):
                assessments.append(PairAssessment(
                    firstID: first.id, secondID: second.id, alignment: nil,
                    candidates: candidates.map {
                        AlignmentCandidate(offsetY: $0.offset, score: Double($0.evidence))
                    },
                    issue: StitchIssue(code: code, pairIndex: pairIndex, detail: Self.detail(for: code)),
                    joinHint: code == .incompatibleDimensions ? nil : matcher.directJoin()))
            }
            kept.append(index)
        }
        let reordered = kept != kept.sorted()
        return StitchAnalysis(inputs: kept.map { inputs[$0] }, pairs: assessments,
                              skippedDuplicateIDs: skipped, reordered: reordered)
    }

    /// The seam for a user-chosen overlap, placed inside agreeing rows when there are any.
    public func manualAlignment(_ first: ScreenshotInput, _ second: ScreenshotInput, offsetY: Int) throws -> PairAlignment {
        let matcher = try OverlapMatcher(signature(for: first), signature(for: second))
        return matcher.manualAlignment(offsetY: offsetY)
    }

    /// The exact offset near a rough, hand-dragged one: where every content row agrees.
    /// Returns nil when nothing nearby agrees, so the hand-chosen offset stays.
    public func snapOffset(_ first: ScreenshotInput, _ second: ScreenshotInput, near offset: Int, radius: Int = 40) throws -> Int? {
        guard radius >= 0, first.size.width == second.size.width, first.size.height > 1 else { return nil }
        let low = offset.subtractingReportingOverflow(radius), high = offset.addingReportingOverflow(radius)
        let start = low.overflow ? 1 : max(1, low.partialValue)
        let end = high.overflow ? first.size.height - 1 : min(first.size.height - 1, high.partialValue)
        guard start <= end else { return nil }
        let matcher = try OverlapMatcher(signature(for: first), signature(for: second))
        var best: OverlapEvaluation?
        for candidate in start...end {
            try Task.checkCancellation()
            guard let evaluation = matcher.evaluate(offset: candidate, reversed: false),
                  evaluation.coversOverlap, evaluation.isConsistent, evaluation.evidence >= 6 else { continue }
            if best == nil || evaluation.rank > best!.rank
                || (evaluation.rank == best!.rank && abs(candidate - offset) < abs(best!.offset - offset)) {
                best = evaluation
            }
        }
        return best?.offset
    }

    /// Joins two screenshots without overlap, dropping the first one's bottom bar and the second one's top bar.
    public func directJoin(_ first: ScreenshotInput, _ second: ScreenshotInput) throws -> PairAlignment {
        let matcher = try OverlapMatcher(signature(for: first), signature(for: second))
        if let join = matcher.directJoin() { return join }
        return PairAlignment(offsetY: first.size.height, seamY: first.size.height, confidence: 0, manuallyConfirmed: true)
    }

    // MARK: Ordering

    private func matcher(_ first: Int, _ second: Int, _ inputs: [ScreenshotInput],
                         _ signatures: [RowSignature], _ exclusions: [UUID: MatchExclusion]) -> OverlapMatcher {
        OverlapMatcher(signatures[first], signatures[second],
                       firstMask: exclusions[inputs[first].id] ?? MatchExclusion(),
                       secondMask: exclusions[inputs[second].id] ?? MatchExclusion())
    }

    /// Places every screenshot by its content using the strongest relations (a maximum
    /// spanning forest), then sorts by position. Unrelated groups keep their picked order.
    private func orderByContent(_ signatures: [RowSignature], _ inputs: [ScreenshotInput],
                                _ exclusions: [UUID: MatchExclusion], adjacent: [PairFinding]) throws -> [Int] {
        struct Edge { let a: Int; let b: Int; let delta: Int; let weight: Int }
        var edges: [Edge] = []
        // Every exact match (including a one-row seam) needs at least one common
        // textured row. A UInt64 covers the engine's 60-input limit.
        var owners: [UInt64: UInt64] = [:]
        var neighbours = [UInt64](repeating: 0, count: signatures.count)
        for (i, frame) in signatures.enumerated() {
            try Task.checkCancellation()
            let bit = UInt64(1) << i
            for y in frame.hashes.indices where !frame.isBlank(y) {
                let hash = frame.hashes[y]
                neighbours[i] |= owners[hash, default: 0]
                owners[hash, default: 0] |= bit
            }
        }
        for a in 0..<signatures.count {
            try Task.checkCancellation()
            for b in (a + 1)..<signatures.count {
                guard b == a + 1 || neighbours[b] & (UInt64(1) << a) != 0 else { continue }
                let finding = b == a + 1 ? adjacent[a] : matcher(a, b, inputs, signatures, exclusions).relate(allowAbove: true)
                switch finding {
                case .below(let evaluation): edges.append(Edge(a: a, b: b, delta: evaluation.offset, weight: evaluation.evidence))
                case .above(let evaluation): edges.append(Edge(a: a, b: b, delta: -evaluation.offset, weight: evaluation.evidence))
                case .duplicate: edges.append(Edge(a: a, b: b, delta: 0, weight: Int.max / 4))
                case .unresolved: continue
                }
            }
        }
        var parent = Array(signatures.indices)
        func root(_ node: Int) -> Int {
            var node = node
            while parent[node] != node { parent[node] = parent[parent[node]]; node = parent[node] }
            return node
        }
        var adjacency = [[(Int, Int)]](repeating: [], count: signatures.count)
        for edge in edges.sorted(by: { $0.weight > $1.weight }) {
            let ra = root(edge.a), rb = root(edge.b)
            guard ra != rb else { continue }
            parent[ra] = rb
            adjacency[edge.a].append((edge.b, edge.delta))
            adjacency[edge.b].append((edge.a, -edge.delta))
        }
        var position = [Int?](repeating: nil, count: signatures.count)
        var order: [Int] = []
        for start in signatures.indices where position[start] == nil {
            var component = [start]
            position[start] = 0
            var queue = [start]
            while let node = queue.popLast() {
                for (next, delta) in adjacency[node] where position[next] == nil {
                    position[next] = position[node]! + delta
                    component.append(next)
                    queue.append(next)
                }
            }
            order += component.sorted { (position[$0]!, $0) < (position[$1]!, $1) }
        }
        return order
    }

    // MARK: Pair matching

    private struct LossyFrame {
        let index: Int
        let image: RasterImage
        let plane: MatchPlane
        private var descriptor: (MatchExclusion, RowDescriptor)?

        init(index: Int, image: RasterImage) throws {
            self.index = index
            self.image = image
            plane = try MatchPlane(image)
        }

        mutating func descriptor(for mask: MatchExclusion) throws -> RowDescriptor {
            if let descriptor, descriptor.0 == mask { return descriptor.1 }
            let value = try RowDescriptor(plane: plane, exclusion: mask, sourceWidth: image.width)
            descriptor = (mask, value)
            return value
        }
    }

    /// Exact row matching first; re-encoded screenshots fall back to tolerant comparison with
    /// shortlist candidates from the frequency-domain matcher.
    private func relateFully(_ first: Int, _ second: Int, inputs: [ScreenshotInput], signatures: [RowSignature],
                             exclusions: [UUID: MatchExclusion], exactFinding: PairFinding?,
                             previousLossy: inout LossyFrame?) throws -> (PairFinding, OverlapMatcher) {
        var matcher = matcher(first, second, inputs, signatures, exclusions)
        let exact = exactFinding ?? matcher.relate(allowAbove: true)
        guard case .unresolved(let code, _) = exact,
              code == .insufficientOverlap || code == .unsupportedMotion else {
            previousLossy = nil
            return (exact, matcher)
        }
        var upper: LossyFrame
        if let previousLossy, previousLossy.index == first { upper = previousLossy }
        else {
            previousLossy = nil
            upper = try LossyFrame(index: first, image: read(inputs[first]))
        }
        previousLossy = nil
        var lower = try LossyFrame(index: second, image: read(inputs[second]))
        let columns = signatures[first].columns
        matcher.comparator = (RowComparator(first: upper.image, second: lower.image, columns: columns),
                              RowComparator(first: lower.image, second: upper.image, columns: columns))
        let firstMask = exclusions[inputs[first].id]
            ?? MatchExclusion(top: matcher.staticTop, bottom: matcher.staticBottom)
        let secondMask = exclusions[inputs[second].id]
            ?? MatchExclusion(top: matcher.staticTop, bottom: matcher.staticBottom)
        let extra = try shortlist(&upper, &lower, firstMask, secondMask)
        let tolerant = matcher.relate(allowAbove: true, extraCandidates: extra)
        matcher.comparator = nil
        previousLossy = lower
        if case .unresolved = tolerant { return (exact, matcher) }
        return (tolerant, matcher)
    }

    /// Both reading directions share the same gray/edge planes and row descriptors.
    private func shortlist(_ upper: inout LossyFrame, _ lower: inout LossyFrame,
                           _ upperMask: MatchExclusion, _ lowerMask: MatchExclusion) throws -> [Int] {
        let first = upper.plane
        let second = lower.plane
        let masks = [(upperMask, first.height), (lowerMask, second.height)]
        guard masks.allSatisfy({ $0.0.top + $0.0.bottom < $0.1 - 16 }) else { return [] }
        let a = try upper.descriptor(for: upperMask)
        let b = try lower.descriptor(for: lowerMask)
        let minimumOverlap = max(12, Int(ceil(8 / a.scale)))
        let forward = try refinedOffsets(first, second, a, b, upperMask, lowerMask, minimumOverlap)
        let backward = try refinedOffsets(second, first, b, a, lowerMask, upperMask, minimumOverlap)
        return forward + backward.map { -$0 }
    }

    private func refinedOffsets(_ first: MatchPlane, _ second: MatchPlane, _ a: RowDescriptor, _ b: RowDescriptor,
                                _ upperMask: MatchExclusion, _ lowerMask: MatchExclusion, _ minimumOverlap: Int) throws -> [Int] {
        let coarse = try RowMatcher.coarse(a, b, minimumOverlap: minimumOverlap)
        let radius = max(8, Int((2 / a.scale).rounded(.up)) + 2)
        var checked = Set<Int>()
        var refined: [(offset: Int, similarity: Double)] = []
        for candidate in coarse {
            try Task.checkCancellation()
            for offset in max(1, candidate.offset - radius)...max(1, candidate.offset + radius)
            where checked.insert(offset).inserted {
                if let score = RowMatcher.score(first, second, offset: offset, firstMask: upperMask,
                                                secondMask: lowerMask, minimumOverlap: minimumOverlap) {
                    refined.append((offset, score.similarity))
                }
            }
        }
        var picked: [Int] = []
        for candidate in refined.sorted(by: { $0.similarity > $1.similarity })
        where picked.allSatisfy({ abs($0 - candidate.offset) > 2 }) {
            picked.append(candidate.offset)
            if picked.count == 8 { break }
        }
        // Very short overlaps can fall below the descriptor window. Add strong direct
        // candidates without displacing FFT candidates or relaxing native RGB verification.
        let touching = first.height - upperMask.bottom - lowerMask.top
        let limit = min(96, touching - 1)
        if limit >= 16 {
            var short: [(Int, Double)] = []
            for overlap in 16...limit {
                let offset = touching - overlap
                if let score = RowMatcher.score(first, second, offset: offset, firstMask: upperMask,
                                                secondMask: lowerMask, minimumOverlap: 12),
                   score.similarity >= 0.94, score.grayMAE <= 6 {
                    short.append((offset, score.similarity))
                }
            }
            for (offset, _) in short.sorted(by: { $0.1 > $1.1 }).prefix(4) where !picked.contains(offset) {
                picked.append(offset)
            }
        }
        return picked
    }

    private static func detail(for code: StitchIssueCode) -> String {
        switch code {
        case .incompatibleDimensions: "Screenshot widths differ."
        case .insufficientTexture: "Too little distinctive scrolling content."
        case .ambiguousMatch: "More than one scrolling position fits."
        case .unsupportedMotion: "Content changed or moved sideways inside the overlap."
        case .invalidAdjustment: "Matching exclusions consume the screenshot."
        default: "No overlap where every row agrees."
        }
    }

    func read(_ input: ScreenshotInput) throws -> RasterImage {
        guard input.size.height <= 32_768 else {
            throw StitchFailure(.resourceLimitExceeded, detail: "Screenshot is too tall for bounded matching.")
        }
        let image: RasterImage
        do { image = try ImageFiles.read(input.fileURL) }
        catch is CancellationError { throw CancellationError() }
        catch let failure as StitchFailure { throw failure }
        catch { throw StitchFailure(.invalidImage, detail: "Unable to decode screenshot.") }
        guard image.size == input.size else { throw StitchFailure(.invalidImage, detail: "Screenshot pixel dimensions changed.") }
        return image
    }
}
