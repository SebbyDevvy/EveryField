import Foundation

/// The ways to give a field a different value.
struct Changes {
    typealias Change = (Any) -> Any

    /// Changes that keep the field set, such as a longer text.
    var ofValue: [Change] = []
    /// Changes that empty it, such as nil or an empty list, or that add an item.
    var ofPresence: [Change] = []
    /// Gives an empty field a value. Returns other values as they are.
    var filled: Change = { $0 }

    /// The first change that gives every row a value that isn't in `used`.
    func values(from values: [Any], avoiding used: [Any]) -> [Any]? {
        for change in ofValue {
            let changed = values.map(change)
            if !changed.contains(where: { new in used.contains { isSame($0, new) } }) { return changed }
        }
        return nil
    }
}

extension Changes {
    init(samples: [Any]) {
        ofValue = samples.map { sample in { _ in sample } }
        filled = { value in
            guard let optional = value as? any OptionalValue, optional.wrappedValue == nil else { return value }
            return samples.first ?? value
        }
    }

    /// Leaves `ofValue` empty for a type it doesn't know.
    init(for type: Any.Type) {
        if let simple = type as? any SimpleValue.Type {
            ofValue = simple.anyChanges
        } else if let cases = type as? any CaseIterable.Type {
            ofValue = Self.allCases(of: cases).map { value in { _ in value } }
        } else if let optional = type as? any OptionalValue.Type {
            let inner = Changes(for: optional.wrappedType)
            let example = Self.example(of: optional.wrappedType)
            ofValue = inner.ofValue.map { change in
                { value in optional.wrap((value as! any OptionalValue).wrappedValue.map(change)) }
            }
            ofPresence = [{ _ in optional.wrap(nil) }]
            filled = { value in
                optional.wrap(((value as! any OptionalValue).wrappedValue ?? example).map(inner.filled))
            }
        } else if let list = type as? any ListValue.Type {
            let inner = Changes(for: list.elementType)
            let example = Self.example(of: list.elementType)
            ofValue = inner.ofValue.map { change in
                { value in list.make((value as! any ListValue).anyElements.map(change)) }
            }
            ofPresence = [{ _ in list.make([]) }]
            filled = { value in
                let elements = (value as! any ListValue).anyElements
                return elements.isEmpty ? list.make(example.map { [$0] } ?? []) : value
            }
        }
    }

    private static func allCases<Cases: CaseIterable>(of type: Cases.Type) -> [Any] {
        type.allCases.map { $0 as Any }
    }

    private static func example(of type: Any.Type) -> Any? {
        if let simple = type as? any SimpleValue.Type { return simple.anyExample }
        if let cases = type as? any CaseIterable.Type { return allCases(of: cases).first }
        if let list = type as? any ListValue.Type { return example(of: list.elementType).map { list.make([$0]) } }
        return nil
    }
}

/// Compares two values of the same type.
func isSame(_ first: Any, _ second: Any) -> Bool {
    func open<Value: Equatable>(_ first: Value) -> Bool { first == second as? Value }
    if let first = first as? any Equatable { return open(first) }

    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    if let first = first as? any Encodable, let second = second as? any Encodable,
       let firstData = try? encoder.encode(first), let secondData = try? encoder.encode(second) {
        return firstData == secondData
    }
    return String(reflecting: first) == String(reflecting: second)
}

// MARK: - Simple types

/// A type with obvious other values to try. Several are tried, in case the app rounds or limits one of them.
protocol SimpleValue {
    static var example: Self { get }
    static var changes: [(Self) -> Self] { get }
}

extension SimpleValue {
    static var anyExample: Any { example }
    static var anyChanges: [Changes.Change] { changes.map { change in { change($0 as! Self) } } }
}

extension FixedWidthInteger {
    static var example: Self { 5 }
    static var changes: [(Self) -> Self] { [{ $0 &+ 1 }, { $0 &+ 10 }, { $0 &- 1 }, { $0 &+ 37 }] }
}

extension BinaryFloatingPoint {
    static var example: Self { 0.5 }
    static var changes: [(Self) -> Self] { [{ $0 + 1 }, { $0 / 2 + 0.125 }, { $0 - 1 }, { $0 + 100 }] }
}

extension Int: SimpleValue {}
extension Int8: SimpleValue {}
extension Int16: SimpleValue {}
extension Int32: SimpleValue {}
extension Int64: SimpleValue {}
extension UInt: SimpleValue {}
extension UInt8: SimpleValue {}
extension UInt16: SimpleValue {}
extension UInt32: SimpleValue {}
extension UInt64: SimpleValue {}
extension Double: SimpleValue {}
extension Float: SimpleValue {}

extension Decimal: SimpleValue {
    static var example: Decimal { 5 }
    static var changes: [(Decimal) -> Decimal] { [{ $0 + 1 }, { $0 / 2 }, { $0 - 1 }, { $0 + 100 }] }
}

extension Bool: SimpleValue {
    static var example: Bool { true }
    // With several rows, swapping true and false can cancel out, so the same value for all is tried too.
    static var changes: [(Bool) -> Bool] { [{ !$0 }, { _ in true }, { _ in false }] }
}

extension String: SimpleValue {
    static var example: String { "example" }
    static var changes: [(String) -> String] { [{ $0 + " changed" }, { "changed " + $0 }] }
}

extension Data: SimpleValue {
    static var example: Data { Data([1, 2, 3]) }
    // The same size, so that an export of only the size doesn't count as the value.
    static var changes: [(Data) -> Data] {
        [{ $0.isEmpty ? example : Data($0.map { $0 ^ 0xFF }) }]
    }
}

extension Date: SimpleValue {
    static var example: Date { Date(timeIntervalSince1970: 1_000_000_000) }
    // More than a year and a bit of every smaller unit, so any date format shows it.
    static var changes: [(Date) -> Date] {
        [{ $0.addingTimeInterval(400 * 86_400 + 3_661) }, { $0.addingTimeInterval(-400 * 86_400 - 3_661) }]
    }
}

extension UUID: SimpleValue {
    static var example: UUID { UUID() }
    static var changes: [(UUID) -> UUID] { [{ _ in UUID() }] }
}

extension URL: SimpleValue {
    static var example: URL { URL(string: "https://example.com/example")! }
    static var changes: [(URL) -> URL] { [{ $0.appending(path: "changed") }] }
}

// MARK: - Types that hold other values

protocol OptionalValue {
    static var wrappedType: Any.Type { get }
    static func wrap(_ value: Any?) -> Any
    var wrappedValue: Any? { get }
}

extension Optional: OptionalValue {
    static var wrappedType: Any.Type { Wrapped.self }
    static func wrap(_ value: Any?) -> Any { value.map { $0 as! Wrapped } as Any }
    var wrappedValue: Any? { map { $0 as Any } }
}

protocol ListValue {
    static var elementType: Any.Type { get }
    static func make(_ elements: [Any]) -> Any
    var anyElements: [Any] { get }
}

extension Array: ListValue {
    static var elementType: Any.Type { Element.self }
    static func make(_ elements: [Any]) -> Any { elements.map { $0 as! Element } }
    var anyElements: [Any] { map { $0 as Any } }
}

extension Set: ListValue {
    static var elementType: Any.Type { Element.self }
    static func make(_ elements: [Any]) -> Any { Set(elements.map { $0 as! Element }) }
    var anyElements: [Any] { map { $0 as Any } }
}
