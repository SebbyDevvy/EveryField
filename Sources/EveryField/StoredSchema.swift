import Foundation
import SwiftData

/// The models and fields of a SwiftData schema, with a way to read and write each one.
@MainActor
struct StoredSchema {
    private(set) var models: [StoredModel] = []
    private(set) var links: [StoredLink] = []
    /// Entities that no listed model leads to.
    private(set) var unknownModels: [Gap] = []

    init(_ schema: Schema, models listed: [any PersistentModel.Type]) {
        var types: [String: any PersistentModel.Type] = [:]
        var queue = listed
        while let type = queue.popLast() {
            let name = entityName(of: type)
            guard types[name] == nil else { continue }
            types[name] = type
            queue += keyPaths(of: type).values.compactMap { modelType(in: Swift.type(of: $0).valueType) }
            if let parent = class_getSuperclass(type) as? any PersistentModel.Type { queue.append(parent) }
        }

        var seenLinks: Set<Set<FieldName>> = []
        for entity in schema.entities.sorted(by: { $0.name < $1.name }) {
            guard let type = types[entity.name] else {
                unknownModels.append(Gap(model: entity.name, field: nil, problem: .unknownModel))
                continue
            }
            let paths = keyPaths(of: type)
            // Inherited fields are checked on the parent model, whose rows include this model's.
            let inherited = Set(entity.inheritedPropertiesByName.keys)
            let fields = entity.attributes
                .filter { !$0.isTransient && !inherited.contains($0.name) }
                .sorted { $0.name < $1.name }
                .map { StoredField(name: $0.name, type: $0.valueType, keyPath: paths[$0.name], model: type) }
            models.append(StoredModel(name: entity.name, type: type, fields: fields))

            for relationship in entity.relationships.sorted(by: { $0.name < $1.name })
            where !inherited.contains(relationship.name) {
                // Both sides of a relationship are the same link, so it's checked once.
                let sides: Set = [
                    FieldName(model: entity.name, field: relationship.name),
                    FieldName(model: relationship.destination, field: relationship.inverseName)
                ]
                guard seenLinks.insert(sides).inserted else { continue }
                links.append(StoredLink(
                    model: entity.name, field: relationship.name,
                    destination: relationship.destination, inverse: relationship.inverseName,
                    type: type, keyPath: paths[relationship.name],
                    destinationType: types[relationship.destination],
                    inverseKeyPath: relationship.inverseName.flatMap { name in
                        types[relationship.destination].flatMap { keyPaths(of: $0)[name] }
                    }
                ))
            }
        }
    }
}

extension StoredSchema {
    func contains(model name: String, field: String?) -> Bool {
        guard let model = models.first(where: { $0.name == name }) else { return false }
        return field == nil
            || model.fields.contains { $0.name == field }
            || links.contains { ($0.model == name && $0.field == field) || ($0.destination == name && $0.inverse == field) }
    }
}

@MainActor
struct StoredModel {
    let name: String
    let type: any PersistentModel.Type
    let fields: [StoredField]

    func rows(in context: ModelContext) throws -> [any PersistentModel] {
        let type = type // Swift 6.4 can't open the stored property directly.
        return try fetchAll(type, in: context)
    }
}

/// One attribute of a model.
struct StoredField {
    struct Access {
        let get: (any PersistentModel) -> Any
        let set: (any PersistentModel, Any) -> Void
        /// The value as the field's own type, or nil if it's another type.
        let convert: (Any) -> Any?
    }

    let name: String
    let type: Any.Type
    let access: Access?

    var typeName: String { "\(type)" }

    init(name: String, type: Any.Type, keyPath: AnyKeyPath?, model: any PersistentModel.Type) {
        self.name = name
        // The key path has the exact type; the schema's own may differ for some attributes.
        self.type = keyPath.map { Swift.type(of: $0).valueType } ?? type
        access = keyPath.flatMap { Self.access($0, model: model, value: Swift.type(of: $0).valueType) }
    }

    private static func access<Model: PersistentModel>(
        _ keyPath: AnyKeyPath, model: Model.Type, value: Any.Type
    ) -> Access? {
        func open<Value>(_: Value.Type) -> Access? {
            guard let path = keyPath as? ReferenceWritableKeyPath<Model, Value> else { return nil }
            return Access(
                get: { ($0 as! Model)[keyPath: path] },
                set: { ($0 as! Model)[keyPath: path] = $1 as! Value },
                convert: { ($0 as? Value).map { $0 as Any } }
            )
        }
        return _openExistential(value, do: open)
    }
}

/// A relationship between two models.
@MainActor
struct StoredLink {
    let model: String
    let field: String
    let destination: String
    let inverse: String?
    let type: any PersistentModel.Type
    let keyPath: AnyKeyPath?
    let destinationType: (any PersistentModel.Type)?
    let inverseKeyPath: AnyKeyPath?

    /// Takes the link away from every row that has one, without saving.
    /// Returns a way to put it back, or nil if no row has a link that can be taken away.
    func unlink(in context: ModelContext) throws -> (() -> Void)? {
        let type = type
        guard let destinationType else { return nil }
        if let keyPath, let undo = try unlink(keyPath, from: type, to: destinationType, in: context) { return undo }
        if let inverseKeyPath { return try unlink(inverseKeyPath, from: destinationType, to: type, in: context) }
        return nil
    }

    private func unlink<From: PersistentModel, To: PersistentModel>(
        _ keyPath: AnyKeyPath, from: From.Type, to: To.Type, in context: ModelContext
    ) throws -> (() -> Void)? {
        let rows = try context.fetch(FetchDescriptor<From>())

        func change<Value>(
            _ path: ReferenceWritableKeyPath<From, Value>, to new: (Value) -> Value?
        ) -> (() -> Void)? {
            let changes = rows.compactMap { row in new(row[keyPath: path]).map { (row, row[keyPath: path], $0) } }
            guard !changes.isEmpty else { return nil }
            for (row, _, new) in changes { row[keyPath: path] = new }
            return { for (row, old, _) in changes { row[keyPath: path] = old } }
        }

        if let path = keyPath as? ReferenceWritableKeyPath<From, To?> {
            return change(path) { $0 == nil ? nil : .some(nil) }
        }
        if let path = keyPath as? ReferenceWritableKeyPath<From, To> {
            // A required link can't be removed, so it moves to another row.
            let others = try context.fetch(FetchDescriptor<To>())
            return change(path) { old in others.first { $0 !== old } }
        }
        // Emptying a list would leave a required link on the other side without a value.
        if let inverse = keyPath == self.keyPath ? inverseKeyPath : self.keyPath,
           inverse is ReferenceWritableKeyPath<To, From> { return nil }
        if let path = keyPath as? ReferenceWritableKeyPath<From, [To]> {
            return change(path) { $0.isEmpty ? nil : [] }
        }
        if let path = keyPath as? ReferenceWritableKeyPath<From, [To]?> {
            return change(path) { ($0 ?? []).isEmpty ? nil : .some([]) }
        }
        return nil
    }
}

// MARK: - Reading a model type

/// The key path of every stored property, by name.
///
/// SwiftData keeps these in `schemaMetadata`, whose contents aren't public, so they're read with `Mirror`.
/// If that ever stops working, fields are reported as unreadable instead of passing.
func keyPaths<Model: PersistentModel>(of model: Model.Type) -> [String: AnyKeyPath] {
    var result: [String: AnyKeyPath] = [:]
    for property in Model.schemaMetadata {
        let parts = Mirror(reflecting: property).children
        guard let name = parts.first(where: { $0.label == "name" })?.value as? String,
              let keyPath = parts.first(where: { $0.label == "keypath" })?.value as? AnyKeyPath else { continue }
        result[name] = keyPath
    }
    return result
}

func storedName<Model: PersistentModel>(of keyPath: PartialKeyPath<Model>) -> String? {
    keyPaths(of: Model.self).first { $0.value == keyPath }?.key
}

private func fetchAll<Model: PersistentModel>(
    _ type: Model.Type, in context: ModelContext
) throws -> [any PersistentModel] {
    try context.fetch(FetchDescriptor<Model>())
}

/// The model that a relationship's type refers to, such as `Tag` in `[Tag]?`.
private func modelType(in type: Any.Type) -> (any PersistentModel.Type)? {
    if let model = type as? any PersistentModel.Type { return model }
    if let optional = type as? any OptionalValue.Type { return modelType(in: optional.wrappedType) }
    if let list = type as? any ListValue.Type { return modelType(in: list.elementType) }
    return nil
}

/// SwiftData names an entity after its type, without the types around it.
/// `Schema.entityName(for:)` does the same, but needs macOS 15 or iOS 18.
func entityName(of type: any PersistentModel.Type) -> String {
    String(describing: type)
}
