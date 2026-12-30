import Foundation
import SwiftData
import Testing
@testable import EveryField

@MainActor
struct ExportTests {
    @Test func completeExportPasses() async throws {
        try await SampleApp.check().checkExport { try SampleApp.export($0) }
    }

    @Test(arguments: [
        "Note.id", "Note.title", "Note.isPinned", "Note.mood", "Note.reminder", "Note.tags", "Note.photo",
        "Profile.showsTips", "Profile.createdAt"
    ])
    func forgottenFieldIsNamed(field: String) async throws {
        let found = try await problems {
            try await SampleApp.check().checkExport { try SampleApp.export($0, forgetting: [field]) }
        }
        #expect(found == ["\(field) is missing from the export: changing it changed nothing"])
    }

    @Test func valueCanAppearAnywhereInTheExport() async throws {
        // The name is gone from the profile, but each note still has it as its owner.
        try await SampleApp.check().checkExport { try SampleApp.export($0, forgetting: ["Profile.name"]) }
    }

    @Test func forgottenModelNamesEveryField() async throws {
        let found = try await problems {
            try await SampleApp.check().checkExport { try SampleApp.export($0, forgetting: ["Note"]) }
        }
        #expect(found.count == 8)
        #expect(found.allSatisfy { $0.hasPrefix("Note.") })
    }

    @Test func forgottenLinkIsNamed() async throws {
        let found = try await problems {
            try await SampleApp.check().checkExport { try SampleApp.export($0, forgetting: ["Note.owner"]) }
        }
        #expect(found == ["Note.owner is missing from the export: removing the link to Profile changed nothing"])
    }

    @Test func failureListsEveryProblem() async throws {
        await #expect {
            try await SampleApp.check().checkExport {
                try SampleApp.export($0, forgetting: ["Note.mood", "Profile.showsTips"])
            }
        } throws: { error in
            "\(error)" == """
                The export check found 2 problems:
                - Note.mood is missing from the export: changing it changed nothing
                - Profile.showsTips is missing from the export: changing it changed nothing
                If one of these is in the export but only accepts some values, give it samples.
                """
        }
    }

    @Test func sayingThatAValueExistsIsNotEnough() async throws {
        let found = try await problems {
            try await SampleApp.check().checkExport { container in
                let notes = try ModelContext(container).fetch(FetchDescriptor<Note>())
                let extra: [String: Any] = ["photos": notes.count { $0.photo != nil }, "tags": notes.map(\.tags.count)]
                return try SampleApp.export(container, forgetting: ["Note.photo", "Note.tags"], extra: extra)
            }
        }
        #expect(found == [
            "Note.photo is only partly in the export: it shows that there is a value, but not the value",
            "Note.tags is only partly in the export: it shows that there is a value, but not the value"
        ])
    }

    // MARK: - Exemptions

    @Test func exemptionsLeaveThingsOut() async throws {
        try await SampleApp.check().checkExport(leavingOut: [
            .field(\Note.photo, because: "Exported as separate files"),
            .field(\Profile.notes, because: "There is only one profile")
        ]) { try SampleApp.export($0, forgetting: ["Note.photo", "Note.owner"]) }

        try await SampleApp.check().checkExport(leavingOut: [
            .model(Note.self, because: "Has its own export")
        ]) { try SampleApp.export($0, forgetting: ["Note"]) }
    }

    @Test func exemptionsMustBeNeededExplainedAndStored() async throws {
        let found = try await problems {
            try await SampleApp.check().checkExport(leavingOut: [
                .field(\Note.title, because: "Not needed"),
                .field(\Note.owner, because: "Not needed"),
                .field(\Note.mood, because: " "),
                .field(\Note.isSelected, because: "Only for the screen")
            ]) { try SampleApp.export($0, forgetting: ["Note.mood"]) }
        }
        #expect(found.count == 4)
        #expect(found.contains("Note.title has an exemption that it doesn't need: remove it"))
        #expect(found.contains("Note.owner has an exemption that it doesn't need: remove it"))
        #expect(found.contains("Note.mood has an exemption without a reason"))
        #expect(found.contains { $0.hasSuffix("there's no stored field with that name") })
    }

    // MARK: - Exports that change by themselves

    @Test func noiseDoesNotCountAsAChange() async throws {
        var exports = 0
        let found = try await problems {
            try await SampleApp.check().checkExport { container in
                exports += 1
                let noise: [String: Any] = ["exportedAt": exports, "exportID": UUID().uuidString]
                return try SampleApp.export(container, forgetting: ["Note.title"], extra: noise)
            }
        }
        #expect(found == ["Note.title is missing from the export: changing it changed nothing"])
    }

    @Test func clockThatTicksDuringAChangeDoesNotCount() async throws {
        // The time only moves on every fifth export, so it's often the same twice in a row.
        var exports = 0
        let found = try await problems {
            try await SampleApp.check().checkExport { container in
                exports += 1
                return try SampleApp.export(container, forgetting: ["Note.mood"], extra: ["exportedAt": exports / 5])
            }
        }
        #expect(found == ["Note.mood is missing from the export: changing it changed nothing"])
    }

    @Test func anotherOrderDoesNotCountAsAChange() async throws {
        let check = FieldCheck(models: [Note.self]) { context in
            for title in ["b", "a"] { context.insert(Note(title: title)) }
        }
        let found = try await problems {
            try await check.checkExport { container in
                var notes = try ModelContext(container).fetch(FetchDescriptor<Note>(sortBy: [SortDescriptor(\.title)]))
                if notes.contains(where: { $0.title.contains("changed") }) { notes.reverse() }
                return try JSONSerialization.data(withJSONObject: notes.map { ["mood": $0.mood.rawValue] })
            }
        }
        #expect(found.contains("Note.title is missing from the export: changing it changed nothing"))
        #expect(!found.contains { $0.hasPrefix("Note.mood") })
    }

    @Test func differentKeysEveryTimeCannotBeCompared() async throws {
        await #expect(throws: UnstableExport.self) {
            try await SampleApp.check().checkExport { try SampleApp.export($0, extra: [UUID().uuidString: 1]) }
        }
    }

    @Test func textExportsWorkToo() async throws {
        let check = FieldCheck(models: [Visit.self], samples: [
            .values(\Visit.place, Place(name: "Park", latitude: 1), Place(name: "Beach", latitude: 2))
        ]) { $0.insert(Visit(place: Place(name: "Home", latitude: 0))) }

        let found = try await problems {
            try await check.checkExport { container in
                let visits = try ModelContext(container).fetch(FetchDescriptor<Visit>())
                let lines = ["Exported \(UUID())", "place"] + visits.map(\.place.name)
                return Data(lines.joined(separator: "\n").utf8)
            }
        }
        #expect(found == ["Visit.kind is missing from the export: changing it changed nothing"])
    }

    // MARK: - Things it can't check by itself

    @Test func customTypesNeedSamples() async throws {
        let check = FieldCheck(models: [Visit.self]) { $0.insert(Visit(place: Place(name: "Home", latitude: 0))) }
        let found = try await problems {
            try await check.checkExport { container in
                let visits = try ModelContext(container).fetch(FetchDescriptor<Visit>())
                return try JSONEncoder().encode(visits.map { [$0.place.name, $0.kind] })
            }
        }
        #expect(found == [
            "Visit.place wasn't checked: add samples: .values(\\Visit.place, …) with two different values of Place"
        ])
    }

    @Test func fieldThatBreaksTheExportIsNamed() async throws {
        struct UnknownKind: Error {}
        let check = FieldCheck(models: [Visit.self], samples: [
            .values(\Visit.place, Place(name: "Park", latitude: 1), Place(name: "Beach", latitude: 2))
        ]) { $0.insert(Visit(place: Place(name: "Home", latitude: 0))) }

        await #expect {
            try await check.checkExport { container in
                let visits = try ModelContext(container).fetch(FetchDescriptor<Visit>())
                guard visits.allSatisfy({ $0.kind == "walk" }) else { throw UnknownKind() }
                return try JSONEncoder().encode(visits.map(\.place))
            }
        } throws: { ($0 as? ExportThrew)?.field == "Visit.kind" }
    }

    @Test func modelWithoutARowIsNamed() async throws {
        let check = FieldCheck(models: [Profile.self, Note.self]) { $0.insert(Profile()) }
        let found = try await problems { try await check.checkExport { try SampleApp.export($0) } }
        #expect(found == [
            "Note wasn't checked: insert at least one row of it in the seed",
            "Note.owner wasn't checked: in the seed, link a row to Profile, or to a second one if a link is required"
        ])
    }

    @Test func relatedModelsAreFoundWithoutBeingListed() async throws {
        let check = FieldCheck(models: [Profile.self]) { $0.insert(Profile()) }
        let found = try await problems { try await check.checkExport { try SampleApp.export($0) } }
        #expect(found.contains("Note wasn't checked: insert at least one row of it in the seed"))
    }
}
