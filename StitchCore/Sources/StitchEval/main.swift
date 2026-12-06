import CoreGraphics
import Foundation
import ImageIO
import StitchCore
import UniformTypeIdentifiers

/// Measures how often screenshot pairs are joined, missed or joined wrongly, and how long it takes.
///
///     StitchEval run <corpus> [--json results.json] [--export folder]
///     StitchEval bench <corpus> [--runs 5]
///     StitchEval convert <corpus> <destination> --format heic|jpeg [--quality 0.9]
///
/// A case is a folder of screenshots in capture order. An optional `truth.json` holds one
/// entry per adjacent pair: a signed offset, "none" when the pair must not be joined, or null.
enum StitchEval {
    enum Expectation: Equatable, Codable {
        case offset(Int), none, unknown

        init(from decoder: Decoder) throws {
            let value = try decoder.singleValueContainer()
            if value.decodeNil() { self = .unknown }
            else if let offset = try? value.decode(Int.self) { self = .offset(offset) }
            else if try value.decode(String.self) == "none" { self = .none }
            else { throw DecodingError.dataCorruptedError(in: value, debugDescription: "Use an offset, \"none\" or null.") }
        }

        func encode(to encoder: Encoder) throws {
            var value = encoder.singleValueContainer()
            switch self {
            case .offset(let offset): try value.encode(offset)
            case .none: try value.encode("none")
            case .unknown: try value.encodeNil()
            }
        }

        var text: String {
            switch self {
            case .offset(let offset): String(offset)
            case .none: "none"
            case .unknown: "-"
            }
        }
    }

    struct Truth: Codable { var offsets: [Expectation] }

    enum Outcome: Equatable {
        case joined(Int), duplicate, unresolved(String)

        var text: String {
            switch self {
            case .joined(let offset): String(offset)
            case .duplicate: "duplicate"
            case .unresolved(let reason): "x " + reason
            }
        }
    }

    enum Verdict: String, CaseIterable {
        case ok, rejected = "ok-rejected", missed = "MISSED", wrong = "WRONG"
        case unverified = "?-joined", open = "?-unresolved"

        init(_ outcome: Outcome, expected: Expectation) {
            switch (expected, outcome) {
            case (.offset(let wanted), .joined(let offset)): self = offset == wanted ? .ok : .wrong
            case (.offset, .duplicate): self = .wrong
            case (.offset, .unresolved): self = .missed
            case (.none, .unresolved): self = .rejected
            case (.none, _): self = .wrong
            case (.unknown, .unresolved): self = .open
            case (.unknown, _): self = .unverified
            }
        }
    }

    struct Case {
        let name: String
        let folder: URL
        let inputs: [ScreenshotInput]
        let truth: [Expectation]?
        var isLossless: Bool { inputs.allSatisfy { $0.fileURL.pathExtension.lowercased() == "png" } }
    }

    struct Row: Codable {
        let `case`: String
        let pair: Int
        let expected: String
        let reference: String
        let engine: String
        let engineVerdict: String
        let discovery: String
        let discoveryStage: String
        let discoveryVerdict: String
    }

    static func main() async throws {
        var arguments = Array(CommandLine.arguments.dropFirst())
        guard !arguments.isEmpty else { return usage() }
        let command = arguments.removeFirst()
        switch command {
        case "run": try await run(arguments)
        case "bench": try await bench(arguments)
        case "convert": try convert(arguments)
        default: usage()
        }
    }

    static func usage() {
        print("""
        StitchEval run <corpus> [--json results.json] [--export folder]
        StitchEval bench <corpus> [--runs 5]
        StitchEval convert <corpus> <destination> --format heic|jpeg [--quality 0.9]
        """)
    }

    // MARK: Arguments and cases

    static func option(_ name: String, in arguments: [String]) -> String? {
        guard let index = arguments.firstIndex(of: name), arguments.indices.contains(index + 1) else { return nil }
        return arguments[index + 1]
    }

    static func positional(_ arguments: [String]) -> [String] {
        var result: [String] = []
        var index = 0
        while index < arguments.count {
            if arguments[index].hasPrefix("--") { index += 2 } else { result.append(arguments[index]); index += 1 }
        }
        return result
    }

    static func cases(in root: URL) throws -> [Case] {
        let manager = FileManager.default
        var folders = [root]
        if let walker = manager.enumerator(at: root, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for case let url as URL in walker where (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                folders.append(url)
            }
        }
        let rootPath = root.standardizedFileURL.path
        var result: [Case] = []
        for folder in folders.sorted(by: { $0.path < $1.path }) {
            let files = try manager.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
                .filter { ["png", "heic", "jpg", "jpeg"].contains($0.pathExtension.lowercased()) }
                .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            guard files.count >= 2 else { continue }
            let inputs = try files.map { ScreenshotInput(fileURL: $0, size: try ImageFiles.metadata($0)) }
            var truth: [Expectation]?
            if let data = try? Data(contentsOf: folder.appendingPathComponent("truth.json")) {
                truth = try JSONDecoder().decode(Truth.self, from: data).offsets
                guard truth?.count == inputs.count - 1 else {
                    throw StitchFailure(.invalidAdjustment, detail: "truth.json in \(folder.path) needs one entry per adjacent pair.")
                }
            }
            var name = String(folder.standardizedFileURL.path.dropFirst(rootPath.count))
            if name.hasPrefix("/") { name.removeFirst() }
            result.append(Case(name: name.isEmpty ? folder.lastPathComponent : name, folder: folder, inputs: inputs, truth: truth))
        }
        return result
    }

    static func milliseconds(_ duration: Duration) -> Double {
        Double(duration.components.seconds) * 1000 + Double(duration.components.attoseconds) / 1e15
    }

    static func median(_ values: [Double]) -> Double {
        guard !values.isEmpty else { return .nan }
        let sorted = values.sorted()
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    static func pad(_ text: String, _ width: Int) -> String {
        text.count >= width ? text : text + String(repeating: " ", count: width - text.count)
    }

    // MARK: Run

    static func run(_ arguments: [String]) async throws {
        guard let path = positional(arguments).first else { return usage() }
        let all = try cases(in: URL(fileURLWithPath: path, isDirectory: true))
        guard !all.isEmpty else { print("No cases with two or more screenshots in \(path)."); return }
        let exportRoot = option("--export", in: arguments).map { URL(fileURLWithPath: $0, isDirectory: true) }
        var rows: [Row] = []
        var engineTally: [Verdict: Int] = [:], discoveryTally: [Verdict: Int] = [:]
        let clock = ContinuousClock()
        for item in all {
            var analysis: StitchAnalysis?
            var failure = ""
            let elapsed = await clock.measure {
                do { analysis = try await StitchEngine().analyze(item.inputs) }
                catch let error as StitchFailure { failure = error.issue.code.rawValue }
                catch { failure = "error" }
            }
            print("\n\(item.name)  (\(item.inputs.count) × \(item.inputs[0].size.width)×\(item.inputs[0].size.height), analyze "
                  + String(format: "%.0f ms", milliseconds(elapsed)) + ")")
            print("  " + pad("pair", 6) + pad("expected", 10) + pad("reference", 24) + pad("engine", 28) + pad("", 14)
                  + pad("discovery", 34) + "")
            for index in 0..<(item.inputs.count - 1) {
                let first = item.inputs[index], second = item.inputs[index + 1]
                let reference = item.isLossless ? try? MatchDiagnostics.exhaustive(first, second) : nil
                var expected = item.truth?[index] ?? .unknown
                if expected == .unknown, let reference, reference.isConfident { expected = .offset(reference.offset) }
                let engine = analysis.map { outcome(of: $0, inputs: item.inputs, pair: index) } ?? .unresolved(failure)
                let (stage, found) = discovery(first, second)
                let engineVerdict = Verdict(engine, expected: expected), discoveryVerdict = Verdict(found, expected: expected)
                engineTally[engineVerdict, default: 0] += 1
                discoveryTally[discoveryVerdict, default: 0] += 1
                let referenceText = reference.map { "\($0.offset) (\($0.support)/\($0.runnerUp))" } ?? "-"
                print("  " + pad("\(index + 1)-\(index + 2)", 6) + pad(expected.text, 10) + pad(referenceText, 24)
                      + pad(engine.text, 28) + pad(engineVerdict.rawValue, 14)
                      + pad("\(found.text) [\(stage)]", 34) + discoveryVerdict.rawValue)
                rows.append(Row(case: item.name, pair: index, expected: expected.text, reference: referenceText,
                                engine: engine.text, engineVerdict: engineVerdict.rawValue,
                                discovery: found.text, discoveryStage: stage, discoveryVerdict: discoveryVerdict.rawValue))
            }
            if let exportRoot, let analysis, analysis.pairs.allSatisfy({ $0.alignment != nil }) {
                try export(analysis, to: exportRoot.appendingPathComponent(item.name))
            }
        }
        print("\nPairs: \(rows.count)")
        for (title, tally) in [("engine   ", engineTally), ("discovery", discoveryTally)] {
            let parts = Verdict.allCases.compactMap { verdict in tally[verdict].map { "\(verdict.rawValue) \($0)" } }
            print("  \(title)  " + parts.joined(separator: ", "))
        }
        if let json = option("--json", in: arguments) {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            try encoder.encode(rows).write(to: URL(fileURLWithPath: json), options: .atomic)
        }
    }

    /// The engine's result for the pair as it was captured, even if the batch was reordered.
    static func outcome(of analysis: StitchAnalysis, inputs: [ScreenshotInput], pair: Int) -> Outcome {
        let skipped = Set(analysis.skippedDuplicateIDs)
        if skipped.contains(inputs[pair + 1].id) { return .duplicate }
        // A skipped duplicate is represented by the screenshot that was kept in its place.
        var kept = pair
        while kept > 0, skipped.contains(inputs[kept].id) { kept -= 1 }
        let first = inputs[kept].id, second = inputs[pair + 1].id
        if let found = analysis.pairs.first(where: { $0.firstID == first && $0.secondID == second }) {
            if let alignment = found.alignment { return .joined(alignment.offsetY) }
            return .unresolved(found.issue?.code.rawValue ?? "unresolved")
        }
        if let found = analysis.pairs.first(where: { $0.firstID == second && $0.secondID == first }),
           let alignment = found.alignment {
            return .joined(-alignment.offsetY)
        }
        return .unresolved("reordered")
    }

    /// The automatic path: a thumbnail hint, the native-height probe when that finds nothing,
    /// then verification on the originals.
    static func discovery(_ first: ScreenshotInput, _ second: ScreenshotInput) -> (stage: String, outcome: Outcome) {
        do {
            let a = try DiscoverySignature(thumbnail: thumbnail(first), original: first.size)
            let b = try DiscoverySignature(thumbnail: thumbnail(second), original: second.size)
            var hint = try a.relation(to: b)
            var stage = "thumbnail"
            if hint == .separate, a.wasDownsampled {
                stage = "probe"
                let probeA = try DiscoveryRowProbe(image: fullImage(first), original: first.size)
                let probeB = try DiscoveryRowProbe(image: fullImage(second), original: second.size)
                hint = probeA.relation(to: probeB)
            }
            if hint == .separate { return (stage, .unresolved("no hint")) }
            switch try NativeScrollFrame(first).verify(hint, to: NativeScrollFrame(second)) {
            case .aligned(let reversed, let alignment, _):
                return (stage, .joined(reversed ? -alignment.offsetY : alignment.offsetY))
            case .duplicate: return (stage, .duplicate)
            case .separate: return (stage, .unresolved("not verified"))
            }
        } catch {
            return ("error", .unresolved("error"))
        }
    }

    static func thumbnail(_ input: ScreenshotInput) throws -> CGImage {
        let size = DiscoverySignature.thumbnailSize(for: input.size)
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                                        kCGImageSourceCreateThumbnailWithTransform: true,
                                        kCGImageSourceThumbnailMaxPixelSize: max(size.width, size.height)]
        guard let source = CGImageSourceCreateWithURL(input.fileURL as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw StitchFailure(.invalidImage)
        }
        return image
    }

    static func fullImage(_ input: ScreenshotInput) throws -> CGImage {
        guard let source = CGImageSourceCreateWithURL(input.fileURL as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw StitchFailure(.invalidImage) }
        return image
    }

    /// Writes the stitched result and the rows where the screenshots join, for a look by eye.
    static func export(_ analysis: StitchAnalysis, to folder: URL) throws {
        let plan = try StitchPlanBuilder.build(analysis)
        try? FileManager.default.removeItem(at: folder)
        _ = try StitchRenderer().export(plan, to: folder, options: ExportOptions(format: .jpeg, sizing: .originalSegments))
        var origin = 0
        var seams: [String] = []
        for pair in analysis.pairs {
            guard let alignment = pair.alignment else { continue }
            seams.append(String(origin + alignment.seamY))
            origin += alignment.offsetY
        }
        try seams.joined(separator: "\n").write(to: folder.appendingPathComponent("seams.txt"), atomically: true, encoding: .utf8)
    }

    // MARK: Bench

    static func bench(_ arguments: [String]) async throws {
        guard let path = positional(arguments).first else { return usage() }
        let runs = max(1, option("--runs", in: arguments).flatMap(Int.init) ?? 5)
        let all = try cases(in: URL(fileURLWithPath: path, isDirectory: true))
        let clock = ContinuousClock()
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("StitchEval-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: scratch) }
        print(pad("case", 34) + pad("images", 8) + pad("decode/img", 12) + pad("analyze", 10) + pad("re-analyze", 12)
              + pad("preview", 10) + "export png   (median ms of \(runs))")
        for item in all {
            var decode: [Double] = [], cold: [Double] = [], warm: [Double] = [], preview: [Double] = [], export: [Double] = []
            for input in item.inputs {
                decode.append(milliseconds(try clock.measure { _ = try ImageFiles.read(input.fileURL) }))
            }
            var analysis: StitchAnalysis?
            for _ in 0..<runs {
                cold.append(milliseconds(try await clock.measure { analysis = try await StitchEngine().analyze(item.inputs) }))
            }
            // An editing session keeps its engine: reordering should not decode again.
            let editor = StitchEngine(reusingEditorSignatures: true)
            _ = try await editor.analyze(item.inputs)
            for _ in 0..<runs {
                warm.append(milliseconds(try await clock.measure {
                    _ = try await editor.analyze(item.inputs.reversed(), autoOrder: false)
                }))
            }
            if let analysis, analysis.pairs.allSatisfy({ $0.alignment != nil }), let plan = try? StitchPlanBuilder.build(analysis) {
                for run in 0..<runs {
                    let folder = scratch.appendingPathComponent("\(item.name.hashValue)-\(run)")
                    preview.append(milliseconds(try await clock.measure {
                        _ = try await StitchRenderer().preview(plan, to: folder.appendingPathComponent("preview"), maxWidth: 1_320,
                                                               tileHeight: 2_048, format: .jpeg, quality: 0.9)
                    }))
                    do {
                        export.append(milliseconds(try clock.measure {
                            _ = try StitchRenderer().export(plan, to: folder.appendingPathComponent("export"))
                        }))
                    } catch is StitchFailure {}
                    try? FileManager.default.removeItem(at: folder)
                }
            }
            func cell(_ values: [Double], _ width: Int) -> String {
                pad(values.isEmpty ? "-" : String(format: "%.1f", median(values)), width)
            }
            print(pad(String(item.name.suffix(32)), 34) + pad(String(item.inputs.count), 8) + cell(decode, 12) + cell(cold, 10)
                  + cell(warm, 12) + cell(preview, 10) + cell(export, 0))
        }
    }

    // MARK: Convert

    /// Re-encodes every case with a lossy codec and records the offsets found on the originals.
    static func convert(_ arguments: [String]) throws {
        let paths = positional(arguments)
        guard paths.count == 2, let format = option("--format", in: arguments), ["heic", "jpeg"].contains(format) else {
            return usage()
        }
        let quality = option("--quality", in: arguments).flatMap(Double.init) ?? 0.9
        let type = format == "heic" ? UTType.heic : UTType.jpeg
        let destination = URL(fileURLWithPath: paths[1], isDirectory: true)
        for item in try cases(in: URL(fileURLWithPath: paths[0], isDirectory: true)) {
            let folder = destination.appendingPathComponent(item.name)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            for input in item.inputs {
                let url = folder.appendingPathComponent(input.fileURL.deletingPathExtension().lastPathComponent)
                    .appendingPathExtension(format == "heic" ? "heic" : "jpg")
                guard let target = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil) else {
                    throw StitchFailure(.storageFailure)
                }
                CGImageDestinationAddImage(target, try fullImage(input),
                                           [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
                guard CGImageDestinationFinalize(target) else { throw StitchFailure(.storageFailure) }
            }
            var offsets = item.truth ?? [Expectation](repeating: .unknown, count: item.inputs.count - 1)
            for index in offsets.indices where offsets[index] == .unknown && item.isLossless {
                if let reference = try? MatchDiagnostics.exhaustive(item.inputs[index], item.inputs[index + 1]),
                   reference.isConfident {
                    offsets[index] = .offset(reference.offset)
                }
            }
            try JSONEncoder().encode(Truth(offsets: offsets)).write(to: folder.appendingPathComponent("truth.json"), options: .atomic)
            print("\(item.name): \(item.inputs.count) images as \(format)")
        }
    }
}

try await StitchEval.main()
