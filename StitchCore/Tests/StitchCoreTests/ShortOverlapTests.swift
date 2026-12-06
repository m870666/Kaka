import Foundation
import Testing
@testable import StitchCore

struct ShortOverlapTests {
    // Each token draws a reproducible, textured row. A negative token draws whitespace.
    private func frame(_ tokens: [Int], width: Int = 128) throws -> RasterImage {
        var bytes = [UInt8](repeating: 255, count: tokens.count * width * 4)
        for (y, token) in tokens.enumerated() where token >= 0 {
            var state = UInt32(token) &* 747_796_405
            for x in 0..<width {
                state = state &* 1_664_525 &+ 1_013_904_223
                let value = UInt8(20 + (state >> 24) % 214)
                let i = (y * width + x) * 4
                bytes[i] = value; bytes[i + 1] = value; bytes[i + 2] = value
            }
        }
        return try RasterImage(width: width, height: tokens.count, rgba: bytes)
    }

    @Test(arguments: [90, 180])
    func sparseTextPrefersWhitespaceAndRejectsAnInteriorConflict(overlap: Int) throws {
        var shared = [Int](repeating: -1, count: overlap)
        shared[overlap / 3] = 1
        shared[overlap / 3 + 1] = 2
        let first = try RowSignature(frame(Array(100..<800) + shared))
        let rest = Array(1000..<1700)
        let second = try RowSignature(frame(shared + rest))
        let matcher = OverlapMatcher(first, second)
        guard case .below(let match) = matcher.relate(allowAbove: true) else {
            Issue.record("Two unique text rows should locate the shared paragraph")
            return
        }
        #expect(match.offset == 700)
        #expect(match.seam > 700 + overlap / 3 + 1)
        shared[overlap - 20] = 3
        let changed = try RowSignature(frame(shared + rest))
        if case .unresolved = OverlapMatcher(first, changed).relate(allowAbove: true) { return }
        Issue.record("The changed interior row must disqualify the sparse match")
    }

    @Test func threeRetinaTransitionsLocateRowsThatAllRecurElsewhere() throws {
        func triplePixels(_ rows: [Int]) -> [Int] { rows.flatMap { [Int](repeating: $0, count: 3) } }
        let shared = triplePixels([4, 1, 3, 2, 5])
        let a = triplePixels(Array(100..<600) + [1, 4, 2, 3, 5]) + shared
        let b = shared + triplePixels([2, 4, 5, 1, 3] + Array(700..<1200))
        let first = try RowSignature(frame(a)), second = try RowSignature(frame(b))
        #expect(first.uniqueRows.isEmpty && second.uniqueRows.isEmpty)
        #expect(Set(first.uniqueSteps.keys).isDisjoint(with: second.uniqueSteps.keys))
        guard case .below(let down) = OverlapMatcher(first, second).relate(allowAbove: true),
              case .above(let up) = OverlapMatcher(second, first).relate(allowAbove: true) else {
            Issue.record("The unique sequence should match in either capture direction")
            return
        }
        #expect(down.offset == a.count - shared.count)
        #expect(up.offset == down.offset)
    }

    @Test func shortJPEGCandidatesStillRequireNativePixelAgreement() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        func jpeg(_ origin: Int) throws -> ScreenshotInput {
            let image = try frame(Array(origin..<(origin + 480)))
            let url = folder.appendingPathComponent("\(origin).jpg")
            try ImageFiles.write(image, to: url, format: .jpeg, jpegQuality: 0.98)
            return ScreenshotInput(fileURL: url, size: image.size)
        }
        let inputs = try [0, 449, 898].map(jpeg)
        let engine = StitchEngine()
        let result = try await engine.analyze(inputs)
        #expect(result.pairs.map { $0.alignment?.offsetY } == [449, 449])
        let unrelated = try await engine.analyze([inputs[0], try jpeg(2000)])
        #expect(unrelated.pairs.first?.alignment == nil)
    }

    @Test func translucentBarsAndTheirShadowsLeaveOnlyVerifiedSeams() throws {
        let height = 400, top = 38, bottom = 24, overlap = 34
        let offset = height - top - bottom - overlap
        func screenshot(_ origin: Int) throws -> RasterImage {
            let source = try frame(Array(origin..<(origin + height)))
            var bytes = source.rgba
            for y in 0..<height {
                if y < top || y >= height - bottom {
                    let tint: UInt8 = origin == 0 ? 180 : 188
                    for x in 0..<source.width {
                        let title = (24..<32).contains(y) || (top - 2..<top).contains(y) || y >= height - bottom
                        var value: UInt8 = title && x % 16 < 3 ? 95 : tint
                        if origin > 0 && (8..<15).contains(y) && x < 26 { value = 40 }
                        // One edge position crosses the strong-edge threshold on the tinted copy.
                        if title && x == 61 { value = tint - (origin == 0 ? 27 : 30) }
                        let i = (y * source.width + x) * 4
                        bytes[i] = value; bytes[i + 1] = value; bytes[i + 2] = value
                    }
                } else if (top..<(top + 6)).contains(y) || (height - bottom - 6..<height - bottom).contains(y) {
                    for x in 0..<source.width {
                        let i = (y * source.width + x) * 4
                        for channel in 0..<3 { bytes[i + channel] -= UInt8(1 + min(y - top, height - bottom - 1 - y)) }
                    }
                }
            }
            return try RasterImage(width: source.width, height: height, rgba: bytes)
        }
        let a = try RowSignature(screenshot(0)), b = try RowSignature(screenshot(offset))
        guard case .below(let match) = OverlapMatcher(a, b).relate(allowAbove: true) else {
            Issue.record("The shadow-free interior should locate both screenshots")
            return
        }
        #expect(match.offset == offset)
        #expect(match.seamRange.lowerBound >= offset + top + 6)
        #expect(match.seamRange.upperBound < height - bottom - 6)
    }
}
