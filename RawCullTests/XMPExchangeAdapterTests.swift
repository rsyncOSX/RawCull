import Foundation
@testable import RawCull
import Testing
import XMPSidecarKit

struct XMPExchangeAdapterTests {
    @Test(arguments: [(-1, -1), (0, 1), (2, 2), (3, 3), (4, 4), (5, 5)])
    func `RawCull ratings export as XMP ratings`(rawCull: Int, xmp: Int) {
        #expect(XMPExchangeAdapter.xmpRating(fromRawCull: rawCull)?.value == xmp)
    }

    @Test
    func `unrated exports nothing`() {
        #expect(XMPExchangeAdapter.xmpRating(fromRawCull: nil) == nil)
    }

    @Test(arguments: [(-1, -1), (1, 0), (2, 2), (5, 5)])
    func `XMP ratings import as RawCull ratings`(xmp: Int, rawCull: Int) {
        #expect(XMPExchangeAdapter.rawCullRating(fromXMP: XMPRating(xmp)) == rawCull)
    }

    @Test
    func `zero and missing import as unrated`() {
        #expect(XMPExchangeAdapter.rawCullRating(fromXMP: XMPRating(0)) == nil)
        #expect(XMPExchangeAdapter.rawCullRating(fromXMP: nil) == nil)
    }

    @Test
    func `items keep order and map ratings`() {
        let items = XMPExchangeAdapter.items(
            fileNames: ["B.ARW", "A.ARW", "C.ARW"],
            ratings: ["A.ARW": 0, "B.ARW": -1],
        )
        #expect(items.map(\.fileName) == ["B.ARW", "A.ARW", "C.ARW"])
        #expect(items.map { $0.appRating?.value } == [-1, 1, nil])
    }

    @Test
    func `unreadable sidecar is reported as a write failure and others are written`() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "RawCullXMPAdapterTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("not XMP".utf8).write(to: folder.appending(path: "A.xmp"))
        let engine = XMPExchangeEngine(
            naming: .replaceExtension,
            store: JSONFileExchangeStateStore(fileURL: folder.appending(path: "state.json")),
        )
        let plan = try await engine.planExport(
            folder: folder,
            items: XMPExchangeAdapter.items(fileNames: ["A.ARW", "B.ARW"], ratings: ["A.ARW": 3, "B.ARW": 4]),
        )
        #expect(XMPExchangeAdapter.blockingCopy(plan).isEmpty)
        let outcome = await engine.apply(plan)
        let failures = XMPExchangeAdapter.writeFailures(in: outcome.results)
        #expect(failures.map(\.fileName) == ["A.ARW"])
        #expect(failures.first?.message.isEmpty == false)
        #expect(outcome.results.last?.outcome == .written)
    }

    @Test
    func `keeper survives an export and import round trip`() async throws {
        let folder = FileManager.default.temporaryDirectory
            .appending(path: "RawCullXMPAdapterTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["A.ARW", "B.ARW"] {
            try Data("raw bytes of \(name)".utf8).write(to: folder.appending(path: name))
        }
        let engine = XMPExchangeEngine(
            naming: .replaceExtension,
            store: JSONFileExchangeStateStore(fileURL: folder.appending(path: "state.json")),
        )
        let ratings = ["A.ARW": 0, "B.ARW": 4]

        let export = try await engine.planExport(
            folder: folder,
            items: XMPExchangeAdapter.items(fileNames: ["A.ARW", "B.ARW"], ratings: ratings),
        )
        let written = await engine.apply(export)
        #expect(written.results.allSatisfy { $0.outcome == .written })
        #expect(engine.existingSidecarNames(for: ["A.ARW", "B.ARW"], in: folder).sorted() == ["A.xmp", "B.xmp"])

        // A fresh engine with no exchange state reads both sidecars as new.
        let reader = XMPExchangeEngine(
            naming: .replaceExtension,
            store: JSONFileExchangeStateStore(fileURL: folder.appending(path: "fresh.json")),
        )
        let imported = try await reader.planImport(
            folder: folder,
            items: XMPExchangeAdapter.items(fileNames: ["A.ARW", "B.ARW"], ratings: [:]),
        )
        let outcome = await reader.apply(imported)
        let states = XMPExchangeAdapter.ratingStates(from: outcome.results)
        #expect(states["A.ARW"] == .some(0))
        #expect(states["B.ARW"] == .some(4))
    }
}
