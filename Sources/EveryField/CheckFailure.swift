import Foundation

/// One thing that a check found.
public struct Gap: Sendable, Equatable, CustomStringConvertible {
    public enum Problem: Sendable, Equatable {
        /// Changing the field didn't change the export.
        case notExported
        /// The export says whether the field is set, or how many items it has, but not what's in it.
        case onlyPresenceExported
        /// Removing the link to the named model didn't change the export.
        case linkNotExported(String)
        /// Rows were still in the store after deletion.
        case rowsLeft(Int)
        /// The row was kept, and the field kept its value.
        case notCleared
        /// The seed has no row of this model, so nothing could be checked.
        case noRows
        /// The seed has no row where this relationship can be taken away.
        case notLinked(String)
        /// The field has a type that can't be changed automatically.
        case needsSamples(String)
        /// The model is part of the schema, but can't be reached from the list of models.
        case unknownModel
        /// SwiftData didn't give access to the field.
        case unreadable
        /// An exemption that covers something that isn't left out. Names the field that showed it.
        case unneeded(seen: String?)
        /// An exemption without a reason.
        case noReason
        /// Samples of another type than the field.
        case wrongSamples(String)
        /// An exemption or samples for something that SwiftData doesn't store.
        case notStored
    }

    public let model: String
    /// Nil when it's about the whole model.
    public let field: String?
    public let problem: Problem

    public var description: String {
        let name = field.map { "\(model).\($0)" } ?? model
        switch problem {
        case .notExported:
            return "\(name) is missing from the export: changing it changed nothing"
        case .onlyPresenceExported:
            return "\(name) is only partly in the export: it shows that there is a value, but not the value"
        case .linkNotExported(let other):
            return "\(name) is missing from the export: removing the link to \(other) changed nothing"
        case .rowsLeft(let count):
            return "\(name) is missing from the deletion: \(count) \(count == 1 ? "row" : "rows") left in the store"
        case .notCleared:
            return "\(name) is missing from the deletion: the row was kept, and so was this value"
        case .noRows:
            return "\(name) wasn't checked: insert at least one row of it in the seed"
        case .notLinked(let other):
            return "\(name) wasn't checked: in the seed, link a row to \(other), or to a second one if a link is required"
        case .needsSamples(let type):
            return "\(name) wasn't checked: add samples: .values(\\\(name), …) with two different values of \(type)"
        case .unknownModel:
            return "\(name) wasn't checked: add it to the list of models"
        case .unreadable:
            return "\(name) wasn't checked: SwiftData didn't give access to it"
        case .unneeded(let seen):
            let example = field == nil ? seen.map { " (\($0) isn't left out)" } ?? "" : ""
            return "\(name) has an exemption that it doesn't need\(example): remove it"
        case .noReason:
            return "\(name) has an exemption without a reason"
        case .notStored:
            return "\(name) has an exemption or samples, but there's no stored field with that name"
        case .wrongSamples(let type):
            return "\(name) has samples of the wrong type: it needs \(type)"
        }
    }
}

/// Thrown when a check finds something. Its description names every gap.
public struct CheckFailure: Error, Equatable, CustomStringConvertible, LocalizedError {
    public enum Check: String, Sendable {
        case export, deletion
    }

    public let check: Check
    public let gaps: [Gap]

    public var description: String {
        let count = gaps.count == 1 ? "1 problem" : "\(gaps.count) problems"
        var lines = ["The \(check.rawValue) check found \(count):"] + gaps.map { "- \($0)" }
        if gaps.contains(where: { $0.problem == .notExported }) {
            lines.append("If one of these is in the export but only accepts some values, give it samples.")
        }
        return lines.joined(separator: "\n")
    }

    public var errorDescription: String? { description }

    static func throwIfNeeded(_ check: Check, _ gaps: [Gap]) throws {
        if !gaps.isEmpty { throw CheckFailure(check: check, gaps: gaps) }
    }
}

/// Thrown when your export throws while a field has another value.
public struct ExportThrew: Error, CustomStringConvertible, LocalizedError {
    /// The model and the field, such as `Note.mood`.
    public let field: String
    public let error: any Error

    public var description: String {
        "The export threw an error after \(field) was changed. If it only accepts some values, give it samples. "
            + "The error: \(error)"
    }

    public var errorDescription: String? { description }
}

/// Thrown when two exports of the same data have different keys, so a change can't be told apart from noise.
public struct UnstableExport: Error, CustomStringConvertible, LocalizedError {
    public var description: String {
        "Two exports of the same data had different keys or lines, so they can't be compared. "
            + "Return the part of the export that stays the same."
    }

    public var errorDescription: String? { description }
}
