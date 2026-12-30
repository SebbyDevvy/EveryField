import Foundation
import SwiftData

/// Checks that an app's data export and data deletion cover every stored field of every SwiftData model.
///
/// The fields come from SwiftData itself, so a new model or field is noticed without updating a list.
/// Both checks run your real code against an in-memory store, and throw a ``CheckFailure`` that names
/// each problem.
@MainActor
public struct FieldCheck {
    private let models: [any PersistentModel.Type]
    private let samples: [Samples]
    private let seed: @MainActor (ModelContext) throws -> Void

    /// - Parameters:
    ///   - models: The same list your app's `ModelContainer` uses, so that new models are noticed.
    ///   - samples: Values to try for fields that can't be changed automatically. See ``Samples``.
    ///   - seed: Inserts at least one row of every model. Optional fields can stay empty.
    public init(
        models: [any PersistentModel.Type],
        samples: [Samples] = [],
        seed: @escaping @MainActor (ModelContext) throws -> Void
    ) {
        self.models = models
        self.samples = samples
        self.seed = seed
    }

    // MARK: - Export

    /// Changes each stored field in turn, and checks that the export changes with it.
    ///
    /// - Parameters:
    ///   - exemptions: Fields and models you leave out on purpose. One that isn't needed also fails.
    ///   - export: Runs your export and returns what it wrote. JSON works best, in any shape.
    public func checkExport(
        leavingOut exemptions: [Exemption] = [],
        export: @MainActor (ModelContainer) async throws -> Data
    ) async throws {
        let container = try seededContainer()
        let context = container.mainContext
        let schema = StoredSchema(container.schema, models: models)
        var exemptions = ExemptionList(exemptions, schema: schema)
        var gaps = exemptions.mistakes + mistakesInSamples(schema) + schema.unknownModels

        // Empty fields get a value first. Otherwise a new value can't be told apart from the field being set at all,
        // and a link that's exported as the other row's name wouldn't show while that name is empty.
        for model in schema.models {
            for field in model.fields where !exemptions.covers(model: model.name, field: field.name) {
                guard let access = field.access else { continue }
                let changes = changes(for: field, in: model)
                for row in try model.rows(in: context) { access.set(row, changes.filled(access.get(row))) }
            }
        }
        try context.save()

        var current = ExportSnapshot(try await export(container))
        let again = ExportSnapshot(try await export(container))
        guard current.paths == again.paths else { throw UnstableExport() }
        current = again

        /// Exports before a change, with it, and after undoing it.
        func isSeen(_ name: String, _ change: () throws -> Void, undo: () throws -> Void) async throws -> Bool {
            let changed: ExportSnapshot
            do {
                try change()
                try context.save()
                changed = ExportSnapshot(try await export(container))
            } catch {
                throw ExportThrew(field: name, error: error)
            }
            try undo()
            try context.save()
            let restored = ExportSnapshot(try await export(container))
            defer { current = restored }
            return changed.differs(from: current, and: restored)
        }

        for model in schema.models {
            let rows = try model.rows(in: context)
            if rows.isEmpty {
                if !exemptions.covers(model: model.name) {
                    gaps.append(Gap(model: model.name, field: nil, problem: .noRows))
                }
                continue
            }

            for field in model.fields {
                let exempt = exemptions.covers(model: model.name, field: field.name)
                guard let access = field.access else {
                    if !exempt { gaps.append(Gap(model: model.name, field: field.name, problem: .unreadable)) }
                    continue
                }
                let name = "\(model.name).\(field.name)"
                let changes = changes(for: field, in: model)
                let original = rows.map(access.get)

                func set(_ values: [Any]) { for (row, value) in zip(rows, values) { access.set(row, value) } }

                var tried = false
                var seen = false
                for change in changes.ofValue where !seen {
                    let changed = original.map(change)
                    guard zip(original, changed).contains(where: { !isSame($0, $1) }) else { continue }
                    tried = true
                    seen = try await isSeen(name, { set(changed) }, undo: { set(original) })
                }
                var presenceSeen = false
                if tried, !seen, !exempt {
                    for change in changes.ofPresence where !presenceSeen {
                        presenceSeen = try await isSeen(name, { set(original.map(change)) }, undo: { set(original) })
                    }
                }

                if exempt {
                    if seen { exemptions.markUnneeded(model: model.name, field: field.name) }
                } else if !tried {
                    gaps.append(Gap(model: model.name, field: field.name, problem: .needsSamples(field.typeName)))
                } else if !seen {
                    gaps.append(Gap(
                        model: model.name, field: field.name, problem: presenceSeen ? .onlyPresenceExported : .notExported
                    ))
                }
            }
        }

        for link in schema.links {
            let exempt = exemptions.covers(link)
            let result = try link.unlink(in: context)
            guard let relink = result else {
                if !exempt { gaps.append(Gap(model: link.model, field: link.field, problem: .notLinked(link.destination))) }
                continue
            }
            // Already unlinked in the context; `isSeen` saves it.
            let seen = try await isSeen("\(link.model).\(link.field)", {}, undo: relink)
            if exempt {
                if seen { exemptions.markUnneeded(link) }
            } else if !seen {
                gaps.append(Gap(model: link.model, field: link.field, problem: .linkNotExported(link.destination)))
            }
        }

        try withExtendedLifetime(container) {
            try CheckFailure.throwIfNeeded(.export, gaps + exemptions.unneeded)
        }
    }

    // MARK: - Deletion

    /// Runs your deletion and checks that no rows are left, reading the store afresh.
    ///
    /// Models in `resettingInPlace` may still have rows. Their fields are checked instead: deletion runs twice,
    /// from different starting values, and a field that keeps its value both times is reported.
    ///
    /// - Parameters:
    ///   - resettingInPlace: Models whose rows you reset, or recreate empty, instead of deleting.
    ///   - exemptions: Fields and models you keep on purpose. One that isn't needed also fails.
    ///   - delete: Runs your deletion.
    public func checkDeletion(
        resettingInPlace: [any PersistentModel.Type] = [],
        leavingOut exemptions: [Exemption] = [],
        delete: @MainActor (ModelContainer) async throws -> Void
    ) async throws {
        let resetNames = Set(resettingInPlace.map { entityName(of: $0) })
        var gaps: [Gap] = []
        var list: ExemptionList?
        /// The values each field held before the first run, and whether it still held one of them after.
        var firstValues: [FieldName: [Any]] = [:]
        var keptInFirst: Set<FieldName> = []

        for run in 1...2 {
            let container = try seededContainer()
            let context = container.mainContext
            let schema = StoredSchema(container.schema, models: models)
            var exemptions = list ?? ExemptionList(exemptions, schema: schema)
            if run == 1 { gaps += exemptions.mistakes + mistakesInSamples(schema) + schema.unknownModels }

            var before: [FieldName: [Any]] = [:]
            for model in schema.models {
                let rows = try model.rows(in: context)
                if rows.isEmpty, run == 1, !exemptions.covers(model: model.name) {
                    gaps.append(Gap(model: model.name, field: nil, problem: .noRows))
                }
                guard resetNames.contains(model.name), !rows.isEmpty else { continue }

                for field in model.fields {
                    let name = FieldName(model: model.name, field: field.name)
                    guard let access = field.access else {
                        if run == 1, !exemptions.covers(model: model.name, field: field.name) {
                            gaps.append(Gap(model: model.name, field: field.name, problem: .unreadable))
                        }
                        continue
                    }
                    let changes = changes(for: field, in: model)
                    let filled = rows.map { changes.filled(access.get($0)) }
                    let values: [Any]?
                    if run == 1 {
                        // Types with few values, such as Bool, may use them all up across several rows.
                        // Then every row starts the same, which leaves a different value for the second run.
                        values = changes.values(from: filled, avoiding: filled) == nil
                            ? filled.map { _ in filled[0] } : filled
                        firstValues[name] = values
                    } else {
                        let first = firstValues[name] ?? []
                        values = changes.values(from: filled, avoiding: first)
                            ?? first.first.flatMap { value in
                                changes.values(from: filled.map { _ in value }, avoiding: first)
                            }
                        if values == nil, !exemptions.covers(model: model.name, field: field.name) {
                            gaps.append(Gap(
                                model: model.name, field: field.name, problem: .needsSamples(field.typeName)
                            ))
                        }
                    }
                    guard let values else { continue }
                    before[name] = values
                    for (row, value) in zip(rows, values) { access.set(row, value) }
                }
            }
            try context.save()

            try await delete(container)

            let fresh = ModelContext(container)
            for model in schema.models {
                let rows = try model.rows(in: fresh)
                let modelExempt = exemptions.covers(model: model.name)
                if rows.isEmpty {
                    exemptions.markUnneeded(model: model.name)
                    continue
                }
                guard resetNames.contains(model.name) else {
                    if run == 1, !modelExempt {
                        gaps.append(Gap(model: model.name, field: nil, problem: .rowsLeft(rows.count)))
                    }
                    continue
                }
                for field in model.fields {
                    let name = FieldName(model: model.name, field: field.name)
                    guard let access = field.access, let old = before[name] else { continue }
                    let kept = rows.contains { row in old.contains { isSame($0, access.get(row)) } }
                    if run == 1 {
                        if kept { keptInFirst.insert(name) }
                    } else if kept, keptInFirst.contains(name) {
                        if !exemptions.covers(model: model.name, field: field.name) {
                            gaps.append(Gap(model: model.name, field: field.name, problem: .notCleared))
                        }
                    } else {
                        exemptions.markUnneeded(model: model.name, field: field.name)
                    }
                }
            }
            list = exemptions
            withExtendedLifetime(container) {}
        }

        try CheckFailure.throwIfNeeded(.deletion, gaps + (list?.unneeded ?? []))
    }

    // MARK: - Shared

    private func seededContainer() throws -> ModelContainer {
        let schema = Schema(models)
        let container = try ModelContainer(
            for: schema,
            configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none)
        )
        try seed(container.mainContext)
        try container.mainContext.save()
        return container
    }

    private func changes(for field: StoredField, in model: StoredModel) -> Changes {
        guard let match = samples.first(where: { $0.model == model.name && $0.field == field.name }),
              let access = field.access else { return Changes(for: field.type) }
        return Changes(samples: match.values.compactMap(access.convert))
    }

    private func mistakesInSamples(_ schema: StoredSchema) -> [Gap] {
        samples.compactMap { item in
            let field = schema.models.first { $0.name == item.model }?.fields.first { $0.name == item.field }
            guard let field else { return Gap(model: item.model, field: item.field, problem: .notStored) }
            guard let access = field.access, item.values.contains(where: { access.convert($0) == nil }) else { return nil }
            return Gap(model: item.model, field: item.field, problem: .wrongSamples(field.typeName))
        }
    }
}
