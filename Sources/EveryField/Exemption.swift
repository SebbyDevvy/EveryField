import SwiftData

/// Something you leave out of the export, or keep when deleting, on purpose.
public struct Exemption: Sendable {
    let model: String
    /// Nil for a whole model.
    let field: String?
    let reason: String

    /// Leaves out one stored field or relationship. An empty reason fails the check.
    @MainActor
    public static func field<Model: PersistentModel>(_ keyPath: PartialKeyPath<Model>, because reason: String) -> Exemption {
        field(storedName(of: keyPath) ?? "\(keyPath)", of: Model.self, because: reason)
    }

    /// Leaves out a field that your tests can't refer to, because it's private.
    @MainActor
    public static func field<Model: PersistentModel>(
        _ name: String, of model: Model.Type, because reason: String
    ) -> Exemption {
        Exemption(model: entityName(of: model), field: name, reason: reason)
    }

    /// Leaves out every field of a model. An empty reason fails the check.
    @MainActor
    public static func model<Model: PersistentModel>(_ model: Model.Type, because reason: String) -> Exemption {
        Exemption(model: entityName(of: model), field: nil, reason: reason)
    }
}

/// Values to try for a field that EveryField can't change by itself.
///
/// You need this for your own `Codable` types, and for fields that only accept some values, such as a string
/// that holds an enum's raw value.
public struct Samples {
    let model: String
    let field: String
    let values: [Any]

    /// Give at least two different values.
    @MainActor
    public static func values<Model: PersistentModel, Value>(
        _ keyPath: KeyPath<Model, Value>, _ values: Value...
    ) -> Samples {
        Samples(
            model: entityName(of: Model.self), field: storedName(of: keyPath) ?? "\(keyPath)", values: values
        )
    }

    /// Samples for a field that your tests can't refer to, because it's private.
    @MainActor
    public static func values<Model: PersistentModel, Value>(
        _ name: String, of model: Model.Type, _ values: Value...
    ) -> Samples {
        Samples(model: entityName(of: model), field: name, values: values)
    }
}

struct FieldName: Hashable {
    let model: String
    let field: String?
}

/// Tracks which exemptions were needed, so stale ones can be reported.
struct ExemptionList {
    private let exemptions: [Exemption]
    private(set) var mistakes: [Gap] = []
    private(set) var unneeded: [Gap] = []

    @MainActor
    init(_ exemptions: [Exemption], schema: StoredSchema) {
        self.exemptions = exemptions
        for item in exemptions {
            if item.reason.allSatisfy(\.isWhitespace) {
                mistakes.append(Gap(model: item.model, field: item.field, problem: .noReason))
            }
            if !schema.contains(model: item.model, field: item.field) {
                mistakes.append(Gap(model: item.model, field: item.field, problem: .notStored))
            }
        }
    }

    func covers(model: String, field: String? = nil) -> Bool {
        exemptions.contains { $0.model == model && ($0.field == nil || $0.field == field) }
    }

    func covers(_ link: StoredLink) -> Bool {
        covers(model: link.model, field: link.field)
            || link.inverse.map { covers(model: link.destination, field: $0) } ?? false
    }

    /// Reports the exemptions that name exactly this field, or this model's fields as a whole.
    mutating func markUnneeded(model: String, field: String? = nil) {
        for item in exemptions where item.model == model && (field == nil || item.field == nil || item.field == field) {
            let gap = Gap(model: model, field: item.field, problem: .unneeded(seen: field))
            if !unneeded.contains(where: { $0.model == gap.model && $0.field == gap.field }) { unneeded.append(gap) }
        }
    }

    mutating func markUnneeded(_ link: StoredLink) {
        // A model that is left out can still have links that other models export.
        for item in exemptions where item.field != nil {
            let isThisSide = item.model == link.model && item.field == link.field
            let isOtherSide = item.model == link.destination && item.field == link.inverse
            if isThisSide || isOtherSide {
                unneeded.append(Gap(model: item.model, field: item.field, problem: .unneeded(seen: item.field)))
            }
        }
    }
}
