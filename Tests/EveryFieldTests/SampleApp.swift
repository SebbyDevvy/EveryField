import Foundation
import SwiftData
@testable import EveryField

// A small app with an export and a deletion that can each forget things.

enum Mood: String, Codable, CaseIterable { case calm, tense }

struct Place: Codable, Hashable {
    var name: String
    var latitude: Double
}

@Model final class Profile {
    var name: String?
    var showsTips = true
    var createdAt = Date.now
    @Relationship(deleteRule: .cascade, inverse: \Note.owner) var notes: [Note] = []

    init(name: String? = nil) { self.name = name }
}

@Model final class Note {
    @Attribute(.unique) var id = UUID()
    var title: String
    private(set) var isPinned = false
    var mood: Mood = Mood.calm
    var reminder: Date?
    var tags: [String] = []
    @Attribute(.externalStorage) var photo: Data?
    var owner: Profile?
    @Transient var isSelected = false

    init(title: String, owner: Profile? = nil) {
        self.title = title
        self.owner = owner
    }
}

@Model final class Visit {
    var place: Place
    var kind = "walk"

    init(place: Place) { self.place = place }
}

@MainActor
enum SampleApp {
    static let models: [any PersistentModel.Type] = [Profile.self, Note.self]

    static func check(samples: [Samples] = []) -> FieldCheck {
        FieldCheck(models: models, samples: samples) { context in
            let profile = Profile()
            context.insert(profile)
            // Two rows, so that swapped values and row order matter.
            context.insert(Note(title: "First", owner: profile))
            context.insert(Note(title: "Second", owner: profile))
        }
    }

    /// `forgetting` takes names such as "Note.title", or "Note" for the whole model.
    static func export(
        _ container: ModelContainer, forgetting: Set<String> = [], extra: [String: Any] = [:]
    ) throws -> Data {
        let context = ModelContext(container)
        func record(_ model: String, _ fields: [String: Any?]) -> [String: Any] {
            fields.filter { !forgetting.contains("\(model).\($0.key)") }.compactMapValues { $0 }
        }
        var json: [String: Any] = extra
        json["people"] = try context.fetch(FetchDescriptor<Profile>()).map {
            record("Profile", [
                "name": $0.name, "showsTips": $0.showsTips, "createdAt": $0.createdAt.timeIntervalSince1970
            ])
        }
        if !forgetting.contains("Note") {
            json["writing"] = try context.fetch(FetchDescriptor<Note>(sortBy: [SortDescriptor(\.title)])).map {
                record("Note", [
                    "id": $0.id.uuidString, "title": $0.title, "isPinned": $0.isPinned, "mood": $0.mood.rawValue,
                    "reminder": $0.reminder?.timeIntervalSince1970, "tags": $0.tags,
                    "photo": $0.photo?.base64EncodedString(), "owner": $0.owner?.name
                ])
            }
        }
        return try JSONSerialization.data(withJSONObject: json)
    }

    static func delete(_ container: ModelContainer, forgetting: Set<String> = [], saves: Bool = true) throws {
        let context = ModelContext(container)
        if !forgetting.contains("Note") {
            for note in try context.fetch(FetchDescriptor<Note>()) { context.delete(note) }
        }
        for profile in try context.fetch(FetchDescriptor<Profile>()) {
            if !forgetting.contains("Profile.name") { profile.name = nil }
            if !forgetting.contains("Profile.showsTips") { profile.showsTips = true }
            if !forgetting.contains("Profile.createdAt") { profile.createdAt = .now }
        }
        if saves { try context.save() }
    }
}

/// The lines of the failure that `body` throws, without the first. Empty when it passes.
@MainActor
func problems(_ body: @MainActor () async throws -> Void) async throws -> [String] {
    do {
        try await body()
        return []
    } catch let failure as CheckFailure {
        return failure.gaps.map(\.description).sorted()
    }
}
