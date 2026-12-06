import Foundation
import Testing
@testable import StitchCore

/// Layouts seen in real iOS screenshots that the opaque, identical bars of the fixtures hide:
/// content under the home indicator and the status bar, changes at both ends of an overlap,
/// sparse pages, and interface elements that repeat from one post to the next.
@Suite("Real-world layouts")
struct RealWorldLayoutTests {
    static let top = ScenarioTests.top, bottom = ScenarioTests.bottom

    // MARK: Device zones

    /// Without a bottom bar the page scrolls under the home indicator, so that strip of the
    /// upper screenshot never equals the clean rows of the lower one.
    @Test(arguments: [150, 80, 40])
    func contentUnderTheHomeIndicatorJoinsWithASmallOverlap(overlap: Int) async throws {
        let scene = try ScenarioTests.Scene("article")
        defer { scene.cleanUp() }
        let viewport = 1400, body = viewport - Self.top
        let indicator = (viewport - 21)..<(viewport - 13)
        func homeIndicator(_ bytes: inout [UInt8], _ width: Int) {
            SyntheticFixture.fill(&bytes, width: width, x: 270, y: indicator.lowerBound, w: 240,
                                  h: indicator.count, color: [20, 22, 26, 255])
        }
        // The same rows behind an opaque bottom bar: the content itself can be located.
        let control = try await StitchEngine().analyze([
            try scene.frame(scroll: 0, viewportHeight: viewport + Self.bottom),
            try scene.frame(scroll: body - overlap, viewportHeight: viewport + Self.bottom)
        ])
        #expect(control.pairs.first?.alignment?.offsetY == body - overlap)

        let shots = try [0, body - overlap].map {
            try scene.frame(scroll: $0, viewportHeight: viewport, bottomBar: false, edit: homeIndicator)
        }
        let analysis = try await StitchEngine().analyze(shots)
        let alignment = try #require(analysis.pairs.first?.alignment)
        #expect(alignment.offsetY == body - overlap)
        #expect(alignment.seamY <= indicator.lowerBound)
    }

    /// A page drawn edge to edge: the clock sits on scrolling content and so does the home indicator.
    @Test(arguments: [200, 90])
    func edgeToEdgePagesJoinDespiteTheClockAndHomeIndicator(overlap: Int) async throws {
        let scene = try ScenarioTests.Scene("article")
        defer { scene.cleanUp() }
        let viewport = 1400
        func overlays(_ bytes: inout [UInt8], _ width: Int) {
            // Dark clock digits and a battery over whatever is behind them.
            for (x, w) in [(40, 16), (62, 16), (90, 16), (112, 16), (680, 52)] {
                SyntheticFixture.fill(&bytes, width: width, x: x, y: 26, w: w, h: 26, color: [18, 18, 20, 255])
            }
            SyntheticFixture.fill(&bytes, width: width, x: 270, y: viewport - 21, w: 240, h: 8, color: [20, 22, 26, 255])
        }
        let step = viewport - overlap - viewport * 3 / 40
        let shots = try [400, 400 + step].map {
            try scene.frame(scroll: $0, viewportHeight: viewport, topBar: false, bottomBar: false, edit: overlays)
        }
        let analysis = try await StitchEngine().analyze(shots)
        let alignment = try #require(analysis.pairs.first?.alignment)
        #expect(alignment.offsetY == step)
        // The join uses rows below the lower screenshot's clock and above the upper one's indicator.
        #expect(alignment.seamY - alignment.offsetY >= 52)
        #expect(alignment.seamY <= viewport - 21)
    }

    // MARK: Changes at both ends

    private static func stripes(_ rows: Range<Int>, seed: Int) -> (inout [UInt8], Int) -> Void {
        { bytes, width in
            for y in rows {
                SyntheticFixture.fill(&bytes, width: width, x: 10, y: y, w: width - 20, h: 1,
                                      color: [UInt8((y * 7 + seed) % 251), 74, UInt8((y * 3 + seed) % 199), 255])
            }
        }
    }

    /// A pinned video at the top of the lower screenshot and a floating bar at the bottom of
    /// the upper one leave a clean stretch in between.
    @Test func aChangedTopAndAChangedBottomLeaveTheMiddleToJoin() async throws {
        let scene = try ScenarioTests.Scene("article")
        defer { scene.cleanUp() }
        let height = ScenarioTests.height, scroll = 683
        let floating = (height - Self.bottom - 150)..<(height - Self.bottom)
        let pinned = Self.top..<(Self.top + 200)
        let plainFirst = try scene.frame(scroll: 0), plainSecond = try scene.frame(scroll: scroll)
        let first = try scene.frame(scroll: 0, edit: Self.stripes(floating, seed: 5))
        let second = try scene.frame(scroll: scroll, edit: Self.stripes(pinned, seed: 90))
        // Either change alone was already accepted.
        for pair in [[first, plainSecond], [plainFirst, second]] {
            #expect(try await StitchEngine().analyze(pair).pairs.first?.alignment?.offsetY == scroll)
        }
        let analysis = try await StitchEngine().analyze([first, second])
        let alignment = try #require(analysis.pairs.first?.alignment)
        #expect(alignment.offsetY == scroll)
        #expect(alignment.seamY - scroll >= pinned.upperBound)
        #expect(alignment.seamY <= floating.lowerBound)
    }

    /// A third change in the middle is no longer two bars: the content itself differs.
    @Test func changesAtBothEndsAndInTheMiddleStayUnresolved() async throws {
        let scene = try ScenarioTests.Scene("article")
        defer { scene.cleanUp() }
        let height = ScenarioTests.height, scroll = 683
        let first = try scene.frame(scroll: 0) { bytes, width in
            Self.stripes((height - Self.bottom - 150)..<(height - Self.bottom), seed: 5)(&bytes, width)
            Self.stripes(1200..<1290, seed: 40)(&bytes, width)
        }
        let second = try scene.frame(scroll: scroll, edit: Self.stripes(Self.top..<(Self.top + 200), seed: 90))
        let analysis = try await StitchEngine().analyze([first, second])
        #expect(analysis.inputs == [first, second])
        #expect(analysis.pairs.first?.alignment == nil)
    }

    /// A toolbar floating over the page hides a stretch near the bottom of the upper
    /// screenshot; the page shows again below it. Seen in Safari on iOS 26 and later.
    @Test(arguments: [850, 900])
    func aFloatingToolbarLeavesASmallOverlapAboveIt(scroll: Int) async throws {
        let scene = try ScenarioTests.Scene("article")
        defer { scene.cleanUp() }
        let viewport = 1400, toolbar = 1180..<1300
        let shots = try [0, scroll].map {
            try scene.frame(scroll: $0, viewportHeight: viewport, bottomBar: false, edit: Self.stripes(toolbar, seed: $0))
        }
        let analysis = try await StitchEngine().analyze(shots)
        let alignment = try #require(analysis.pairs.first?.alignment)
        #expect(alignment.offsetY == scroll)
        #expect(alignment.seamY <= toolbar.lowerBound)
    }

    // MARK: Duplicates

    /// Rows of noise stand for text; -1 is blank; -2 and below is a smooth picture row.
    private func image(_ tokens: [Int], width: Int = 160) throws -> RasterImage {
        var bytes = [UInt8](repeating: 255, count: tokens.count * width * 4)
        for (y, token) in tokens.enumerated() where token != -1 {
            var state = UInt32(truncatingIfNeeded: token) &* 747_796_405
            for x in 0..<width {
                let i = (y * width + x) * 4
                if token >= 0 {
                    state = state &* 1_664_525 &+ 1_013_904_223
                    let value = UInt8(20 + (state >> 24) % 214)
                    bytes[i] = value; bytes[i + 1] = value; bytes[i + 2] = value
                } else {
                    // A gentle ramp: no edges at all, yet no two picture rows are alike.
                    let phase = (-token) % 97
                    bytes[i] = UInt8(60 + (x + phase) % 120); bytes[i + 1] = UInt8(80 + (x / 2 + phase) % 90)
                    bytes[i + 2] = UInt8(120 + phase)
                }
            }
        }
        return try RasterImage(width: width, height: tokens.count, rgba: bytes)
    }

    private func screen(body: [Int]) throws -> RowSignature {
        try RowSignature(image(Array(1000..<1070) + body + Array(2000..<2060)))
    }

    /// Two bars full of detail must not outvote a nearly empty page that has scrolled.
    @Test func aSparsePageThatScrolledIsNotADuplicate() throws {
        func page(textAt row: Int) -> [Int] {
            var rows = [Int](repeating: -1, count: 400)
            for i in 0..<5 { rows[row + i] = 300 + i }
            return rows
        }
        let first = try screen(body: page(textAt: 240)), second = try screen(body: page(textAt: 140))
        guard case .below(let match) = OverlapMatcher(first, second).relate(allowAbove: true) else {
            Issue.record("The five text rows moved up by 100 rows; this is a scroll, not the same screen")
            return
        }
        #expect(match.offset == 100)
    }

    /// A picture without hard edges still differs row by row once it has scrolled.
    @Test func aSmoothPictureThatScrolledIsNotADuplicate() throws {
        let first = try screen(body: (0..<400).map { -($0 + 2) })
        let second = try screen(body: (100..<500).map { -($0 + 2) })
        if case .duplicate = OverlapMatcher(first, second).relate(allowAbove: true) {
            Issue.record("Every picture row changed; dropping the second screenshot would lose content")
        }
        #expect(OverlapMatcher(first, first).duplicateEvidence() != nil)
    }

    // MARK: Repeated interface

    /// The same avatar opens two different posts. Its last rows above the bottom bar of one
    /// screenshot equal its rows below the top bar of another, which is not an overlap.
    /// Found in real feed screenshots, where the pair was joined in reverse order.
    @Test func aRepeatedAvatarAtTheEdgesIsNotAnOverlap() async throws {
        let width = 390, height = 800, bar = 64, visible = 30
        func shot(shapeTop: Int, seed: Int) throws -> ScreenshotInput {
            var bytes = [UInt8](repeating: 255, count: width * height * 4)
            func put(_ x: Int, _ y: Int, _ color: [Double], _ coverage: Double) {
                guard (0..<width).contains(x), (0..<height).contains(y), coverage > 0 else { return }
                let i = (y * width + x) * 4
                for c in 0..<3 { bytes[i + c] = UInt8((Double(bytes[i + c]) * (1 - coverage) + color[c] * coverage).rounded()) }
            }
            // Posts: lines of "text" that differ between the two screenshots.
            var state = UInt32(seed) &* 2_654_435_761
            for y in stride(from: bar + 90, to: height - bar - 90, by: 34) {
                for x in 24..<(width - 24) {
                    state = state &* 1_664_525 &+ 1_013_904_223
                    if (state >> 28) < 6 { for dy in 0..<14 { put(x, y + dy, [30, 34, 40], 1) } }
                }
            }
            // An antialiased shape that narrows to a point: every row is different, and all are narrow.
            for dy in 0..<(visible + 60) {
                let half = Double(visible + 60 - dy) * 0.55
                for x in 20..<110 {
                    let distance = half - abs(Double(x) - 62.5)
                    put(x, shapeTop + dy, [58, 160, 150], min(1, max(0, distance + 0.5)))
                }
            }
            // Opaque bars, identical in both screenshots.
            for y in Array(0..<bar) + Array((height - bar)..<height) {
                for x in 0..<width {
                    let on = (x / 9 + y / 7) % 3 == 0
                    put(x, y, on ? [90, 96, 110] : [236, 238, 242], 1)
                }
            }
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("avatar-\(UUID().uuidString).png")
            let image = try RasterImage(width: width, height: height, rgba: bytes)
            try ImageFiles.write(image, to: url)
            return ScreenshotInput(fileURL: url, size: image.size)
        }
        // First: only the shape's last rows show below the top bar. Second: the whole shape,
        // ending exactly at the bottom bar.
        let first = try shot(shapeTop: bar - 60, seed: 3)
        let second = try shot(shapeTop: height - bar - visible - 60, seed: 8)
        defer { for input in [first, second] { try? FileManager.default.removeItem(at: input.fileURL) } }
        let a = try RowSignature(StitchEngine().read(first)), b = try RowSignature(StitchEngine().read(second))
        if case .above = OverlapMatcher(a, b).relate(allowAbove: true) {
            Issue.record("A narrow shape shared by two posts must not place the second screenshot above the first")
        }
        let analysis = try await StitchEngine().analyze([first, second])
        #expect(analysis.inputs == [first, second])
        #expect(analysis.pairs.first?.alignment == nil)
    }
}
