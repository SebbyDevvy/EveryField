import Foundation
import SwiftData
import Testing
@testable import EveryField

@MainActor
struct DeletionTests {
    @Test func completeDeletionPasses() async throws {
        try await SampleApp.check().checkDeletion(resettingInPlace: [Profile.self]) { try SampleApp.delete($0) }
    }

    @Test func forgottenModelIsNamed() async throws {
        let found = try await problems {
            try await SampleApp.check().checkDeletion(resettingInPlace: [Profile.self]) {
                try SampleApp.delete($0, forgetting: ["Note"])
            }
        }
        #expect(found == ["Note is missing from the deletion: 2 rows left in the store"])
    }

    @Test(arguments: ["Profile.name", "Profile.showsTips", "Profile.createdAt"])
    func forgottenFieldIsNamed(field: String) async throws {
        let found = try await problems {
            try await SampleApp.check().checkDeletion(resettingInPlace: [Profile.self]) {
                try SampleApp.delete($0, forgetting: [field])
            }
        }
        #expect(found == ["\(field) is missing from the deletion: the row was kept, and so was this value"])
    }

    @Test func keptRowsMustBeDeclared() async throws {
        let found = try await problems { try await SampleApp.check().checkDeletion { try SampleApp.delete($0) } }
        #expect(found == ["Profile is missing from the deletion: 1 row left in the store"])
    }

    @Test func deletionThatIsNotSavedFails() async throws {
        let found = try await problems {
            try await SampleApp.check().checkDeletion(resettingInPlace: [Profile.self]) {
                try SampleApp.delete($0, saves: false)
            }
        }
        #expect(found.count == 4)
    }

    @Test func batchDeletionAndANewRowPass() async throws {
        try await SampleApp.check().checkDeletion(resettingInPlace: [Profile.self]) { container in
            let context = ModelContext(container)
            try context.fetch(FetchDescriptor<Profile>()).forEach(context.delete)
            try context.fetch(FetchDescriptor<Note>()).forEach(context.delete)
            context.insert(Profile())
            try context.save()
        }
    }

    @Test func valueCopiedToANewRowIsNamed() async throws {
        let found = try await problems {
            try await SampleApp.check().checkDeletion(resettingInPlace: [Profile.self]) { container in
                let context = ModelContext(container)
                let name = try context.fetch(FetchDescriptor<Profile>()).first?.name
                try context.fetch(FetchDescriptor<Profile>()).forEach(context.delete)
                context.insert(Profile(name: name))
                try context.save()
            }
        }
        #expect(found == ["Profile.name is missing from the deletion: the row was kept, and so was this value"])
    }

    @Test func resetOfOnlyTheFirstRowIsNoticed() async throws {
        let check = FieldCheck(models: SampleApp.models) { context in
            for tips in [true, false] {
                let profile = Profile(name: "Ada")
                profile.showsTips = tips
                context.insert(profile)
                context.insert(Note(title: "Note", owner: profile))
            }
        }
        try await check.checkDeletion(resettingInPlace: [Profile.self]) { try SampleApp.delete($0) }

        let found = try await problems {
            try await check.checkDeletion(resettingInPlace: [Profile.self]) { container in
                let context = ModelContext(container)
                try context.fetch(FetchDescriptor<Note>()).forEach(context.delete)
                let first = try context.fetch(FetchDescriptor<Profile>()).first
                first?.name = nil
                first?.showsTips = true
                first?.createdAt = .now
                try context.save()
            }
        }
        #expect(found.count == 3)
    }

    @Test func exemptionsKeepThings() async throws {
        try await SampleApp.check().checkDeletion(resettingInPlace: [Profile.self], leavingOut: [
            .field(\Profile.createdAt, because: "Says nothing about the person"),
            .model(Note.self, because: "Built-in examples")
        ]) { try SampleApp.delete($0, forgetting: ["Profile.createdAt", "Note"]) }
    }

    @Test func unneededExemptionsFail() async throws {
        let found = try await problems {
            try await SampleApp.check().checkDeletion(resettingInPlace: [Profile.self], leavingOut: [
                .field(\Profile.name, because: "Not needed"),
                .model(Note.self, because: "Not needed")
            ]) { try SampleApp.delete($0) }
        }
        #expect(found == [
            "Note has an exemption that it doesn't need: remove it",
            "Profile.name has an exemption that it doesn't need: remove it"
        ])
    }
}
