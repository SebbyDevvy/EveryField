import Foundation
import SwiftData
import Testing
@testable import EveryField

@Model final class Everything {
    var int = 0
    var int8: Int8 = 127
    var int16: Int16 = 0
    var int32: Int32 = 0
    var int64: Int64 = 0
    var uint8: UInt8 = 255
    var double = 0.0
    var float: Float = 0
    var decimal = Decimal(0)
    var bool = false
    var string = ""
    var data = Data()
    var date = Date.now
    var uuid = UUID()
    var url: URL?
    var mood: Mood?
    var moods: [Mood] = []
    var numbers: [Int]?
    var words: Set<String> = []

    init() {}
}

@Model final class Sketch {
    private var shapesData = Data()
    var shapes: [String] {
        get { (try? JSONDecoder().decode([String].self, from: shapesData)) ?? [] }
        set { shapesData = (try? JSONEncoder().encode(newValue)) ?? Data() }
    }

    init() {}
}

// Model inheritance needs Xcode 26.
#if compiler(>=6.2)
@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
@Model class Trip {
    var name = ""
    init() {}
}

@available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *)
@Model final class BusinessTrip: Trip {
    var budget = 0
    override init() { super.init() }
}
#endif

@Model final class Folder {
    var name = ""
    @Relationship(inverse: \Page.folder) var pages: [Page] = []
    init() {}
}

@Model final class Page {
    var text = ""
    var folder: Folder
    init(folder: Folder) { self.folder = folder }
}

@MainActor
struct TypeTests {
    private let everything = FieldCheck(models: [Everything.self]) { $0.insert(Everything()) }

    private func values(_ container: ModelContainer) throws -> [Everything] {
        try ModelContext(container).fetch(FetchDescriptor<Everything>())
    }

    private func export(_ item: Everything) -> Data {
        let fields: [Any?] = [
            item.int, item.int8, item.int16, item.int32, item.int64, item.uint8, item.double, item.float,
            item.decimal, item.bool, item.string, [UInt8](item.data), item.date.timeIntervalSince1970, item.uuid,
            item.url?.absoluteString, item.mood?.rawValue, item.moods.map(\.rawValue), item.numbers, item.words.sorted()
        ]
        return Data(fields.map { $0.map { "\($0)" } ?? "nothing" }.joined(separator: "\n").utf8)
    }

    @Test func commonTypesNeedNoSamples() async throws {
        try await everything.checkExport { export(try values($0)[0]) }
    }

    @Test func commonTypesAreAllNoticedWhenForgotten() async throws {
        let exported = try await problems { try await everything.checkExport { _ in Data("nothing".utf8) } }
        #expect(exported.count == 19)
        #expect(exported.allSatisfy { $0.contains("is missing from the export") })

        let deleted = try await problems {
            try await everything.checkDeletion(resettingInPlace: [Everything.self]) { _ in }
        }
        #expect(deleted.count == 19)
        #expect(deleted.allSatisfy { $0.contains("is missing from the deletion") })
    }

    @Test func privateFieldsAreNamedByText() async throws {
        func check(_ samples: Samples...) -> FieldCheck {
            FieldCheck(models: [Sketch.self], samples: samples) { $0.insert(Sketch()) }
        }
        func export(_ container: ModelContainer) throws -> Data {
            try JSONEncoder().encode(ModelContext(container).fetch(FetchDescriptor<Sketch>()).map(\.shapes))
        }
        let circle = Data(#"["circle"]"#.utf8), square = Data(#"["square"]"#.utf8)

        try await check(.values("shapesData", of: Sketch.self, circle, square)).checkExport { try export($0) }
        try await check().checkExport(leavingOut: [
            .field("shapesData", of: Sketch.self, because: "A cache")
        ]) { _ in Data("nothing".utf8) }

        let misspelled = try await problems {
            try await check(.values("shapeData", of: Sketch.self, circle, square)).checkExport { try export($0) }
        }
        #expect(misspelled.contains(
            "Sketch.shapeData has an exemption or samples, but there's no stored field with that name"
        ))
        let wrongType = try await problems {
            try await check(.values("shapesData", of: Sketch.self, 1, 2)).checkExport { try export($0) }
        }
        #expect(wrongType.contains("Sketch.shapesData has samples of the wrong type: it needs Data"))
    }

    @Test func requiredLinksMoveToAnotherRow() async throws {
        let check = FieldCheck(models: [Folder.self, Page.self]) { context in
            let folders = [Folder(), Folder()]
            folders.forEach(context.insert)
            context.insert(Page(folder: folders[0]))
        }
        func export(_ container: ModelContainer, links: Bool) throws -> Data {
            let context = ModelContext(container)
            let folders = try context.fetch(FetchDescriptor<Folder>()).map(\.name)
            let pages = try context.fetch(FetchDescriptor<Page>()).map { page in
                [page.text] + (links ? ["\(page.folder.persistentModelID.hashValue)"] : [])
            }
            return try JSONEncoder().encode(["folders": [folders], "pages": pages])
        }
        try await check.checkExport { try export($0, links: true) }
        let found = try await problems { try await check.checkExport { try export($0, links: false) } }
        #expect(found == ["Folder.pages is missing from the export: removing the link to Page changed nothing"])
    }

#if compiler(>=6.2)
    @Test func inheritedFieldsAreCheckedOnce() async throws {
        guard #available(macOS 26, iOS 26, tvOS 26, watchOS 26, visionOS 26, *) else { return }
        let check = FieldCheck(models: [Trip.self, BusinessTrip.self]) { $0.insert(BusinessTrip()) }
        let found = try await problems { try await check.checkExport { _ in Data("nothing".utf8) } }
        #expect(found == [
            "BusinessTrip.budget is missing from the export: changing it changed nothing",
            "Trip.name is missing from the export: changing it changed nothing"
        ])
    }
#endif
}
