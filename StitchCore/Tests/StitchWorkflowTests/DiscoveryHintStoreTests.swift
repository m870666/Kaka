import Foundation
import Testing
import StitchCore
@testable import StitchWorkflow

@MainActor
struct DiscoveryHintStoreTests {
    let now = Date(timeIntervalSince1970: 2_000_000)

    func assets(_ prefix: String, count: Int, endingSecondsAgo: Double) -> [ScreenshotAsset] {
        (0..<count).map { index in
            ScreenshotAsset(id: "\(prefix)\(index)", size: DiscoveryTestImages.size,
                            createdAt: now.addingTimeInterval(-endingSecondsAgo - Double(count - index) * 5))
        }
    }

    func temporaryFile() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("KakaHints-" + UUID().uuidString).appendingPathComponent("hints.json")
    }

    /// What a card shows, without the per-import input identifiers.
    func summary(_ library: StitchLibrary) -> [String] {
        library.cards.map { card in
            let seams = card.session.analysis?.pairs.map { "\($0.alignment?.offsetY ?? -1)/\($0.alignment?.seamY ?? -1)" } ?? []
            return "\(card.id) \(card.screenshotCount) \(seams.joined(separator: ","))"
        }
    }

    @Test func knownNeighboursAreNotComparedAgainAfterRelaunch() async {
        let store = MemoryDiscoveryHints()
        let photos = LibraryPhotos(assets: assets("old", count: 3, endingSecondsAgo: 3_600)
            + assets("new", count: 2, endingSecondsAgo: 0))
        let first = StitchLibrary(photoLibrary: photos, discoveryHints: store)
        await first.refresh(now: now)
        #expect(first.cards.map(\.screenshotCount) == [2, 3])
        // The runs are an hour apart, so only neighbours inside each run are compared.
        #expect(store.load().count == 3)
        let requested = await photos.thumbnailIDs.count
        #expect(requested > 0)

        let second = StitchLibrary(photoLibrary: photos, discoveryHints: store)
        await second.refresh(now: now)
        #expect(await photos.thumbnailIDs.count == requested)
        #expect(summary(second) == summary(first))
    }

    @Test func onlyPairsWithAChangedScreenshotAreComparedAgain() async {
        let store = MemoryDiscoveryHints()
        let original = assets("page", count: 5, endingSecondsAgo: 0)
        let photos = LibraryPhotos(assets: original)
        let first = StitchLibrary(photoLibrary: photos, discoveryHints: store)
        await first.refresh(now: now)
        let before = store.load()
        #expect(before.count == 4)
        let requested = await photos.thumbnailIDs.count

        var edited = original
        edited[3] = ScreenshotAsset(id: "page3", size: DiscoveryTestImages.size, createdAt: original[3].createdAt,
                                    modifiedAt: now)
        await photos.setAssets(edited)
        let second = StitchLibrary(photoLibrary: photos, discoveryHints: store)
        await second.refresh(now: now)
        #expect(Set(await photos.thumbnailIDs.dropFirst(requested)) == ["page2", "page3", "page4"])
        #expect(second.cards.map(\.screenshotCount) == [5])
        let after = store.load()
        #expect(after.count == 4)
        // The two untouched pairs are carried over; the pairs around page3 have new keys.
        #expect(Set(after.keys).intersection(before.keys).count == 2)
        #expect(after.values.allSatisfy { hint in before.values.contains(hint) })
    }

    @Test func aDifferentAlgorithmVersionDiscardsEveryStoredHint() async {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let photos = LibraryPhotos(assets: assets("page", count: 3, endingSecondsAgo: 0))
        let first = StitchLibrary(photoLibrary: photos, discoveryHints: FileDiscoveryHints(url: url, version: 1))
        await first.refresh(now: now)
        #expect(FileDiscoveryHints(url: url, version: 1).load().count == 2)
        #expect(FileDiscoveryHints(url: url, version: 2).load().isEmpty)
        let requested = await photos.thumbnailIDs.count

        let second = StitchLibrary(photoLibrary: photos, discoveryHints: FileDiscoveryHints(url: url, version: 2))
        await second.refresh(now: now)
        #expect(Set(await photos.thumbnailIDs.dropFirst(requested)) == ["page0", "page1", "page2"])
        #expect(summary(second) == summary(first))
        // The file now belongs to the new version.
        #expect(FileDiscoveryHints(url: url, version: 2).load().count == 2)
        #expect(FileDiscoveryHints(url: url, version: 1).load().isEmpty)
    }

    @Test func fileStoreRoundTripsEveryKindOfHint() {
        let url = temporaryFile()
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let store = FileDiscoveryHints(url: url)
        #expect(store.load().isEmpty)
        let hints: [String: ScrollHint] = ["a|b": .separate, "b|c": .duplicate, "c|d": .scroll(offset: -74, radius: 3)]
        store.save(hints)
        #expect(FileDiscoveryHints(url: url).load() == hints)
        try? Data("not json".utf8).write(to: url)
        #expect(store.load().isEmpty)
    }

    @Test func keysNameContentAndIgnoreCaptureTimeAndPhotoNeighbours() async throws {
        let store = MemoryDiscoveryHints()
        let original = assets("page", count: 2, endingSecondsAgo: 0)
        let photos = LibraryPhotos(assets: original)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("KakaHints-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        try await RecentScreenshotDiscovery(photos: photos, directory: directory, hintStore: store)
            .scan([ScreenshotGroup(assets: original)]) { _ in }
        let size = DiscoveryTestImages.size
        #expect(Array(store.load().keys) == ["5:page0@0.0/\(size.width)x\(size.height)|5:page1@0.0/\(size.width)x\(size.height)"])
        let requested = await photos.thumbnailIDs.count

        let moved = original.map {
            ScreenshotAsset(id: $0.id, size: $0.size, createdAt: $0.createdAt?.addingTimeInterval(1), separatedFromNewer: true)
        }
        try await RecentScreenshotDiscovery(photos: photos, directory: directory, hintStore: store)
            .scan([ScreenshotGroup(assets: moved)]) { _ in }
        #expect(await photos.thumbnailIDs.count == requested)
    }

    @Test func aCancelledScanKeepsFinishedComparisonsAndDropsFormerNeighbours() async throws {
        let store = MemoryDiscoveryHints()
        let run = assets("page", count: 3, endingSecondsAgo: 0)
        let photos = LibraryPhotos(assets: run)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("KakaHints-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let discovery = RecentScreenshotDiscovery(photos: photos, directory: directory, hintStore: store)
        await #expect(throws: CancellationError.self) {
            try await discovery.scan([ScreenshotGroup(assets: run)]) { _ in throw CancellationError() }
        }
        #expect(store.load().count == 2)

        try await discovery.scan([ScreenshotGroup(assets: Array(run.prefix(2)))]) { _ in }
        #expect(store.load().count == 1)
    }
}
