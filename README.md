# EveryField

A test that fails when your data export or your "delete all my data" button misses a SwiftData model or field.

Apps that export and delete personal data usually list their models by hand, once for each. Then someone adds a field and forgets one of the lists. Nothing crashes and no test fails, but the export is incomplete, or the data is still there after it was "deleted".

EveryField gets the fields from SwiftData itself, so there's no list to keep up to date:

```
The export check found 2 problems:
- Note.mood is missing from the export: changing it changed nothing
- Tag wasn't checked: insert at least one row of it in the seed
If one of these is in the export but only accepts some values, give it samples.
```

It's a small Swift package for your test target, with no dependencies.

## Install

```swift
.package(url: "https://github.com/SebbyDevvy/EveryField", from: "0.1.0")
```

Add it to a test target, not to your app.

## Use it

Give it your models, one row of each, and your own export and deletion code.

```swift
import EveryField
import SwiftData
import Testing

@MainActor
struct PersonalDataTests {
    let check = FieldCheck(models: AppSchema.models) { context in
        let profile = Profile()
        context.insert(profile)
        context.insert(Note(title: "Hello", owner: profile))
    }

    @Test func exportIsComplete() async throws {
        try await check.checkExport { container in
            try DataExporter().export(from: ModelContext(container)) // returns Data
        }
    }

    @Test func deletionIsComplete() async throws {
        try await check.checkDeletion { container in
            try DataEraser().deleteEverything(in: ModelContext(container))
        }
    }
}
```

Use the same list of models as your app's `ModelContainer`. Then a new model fails the test until you've dealt with it. Optional fields can stay empty in your rows, because EveryField fills them in.

Your code runs against a store in memory, so the app's real data isn't touched. It works with XCTest too, since a failed check throws an error.

## How it works

**Export.** It changes one field, runs your export, puts the field back and runs it again. If the export didn't change and change back, the field isn't in it. So your export can use any names and any structure, and things that differ every time, such as the date of the export, don't count.

**Deletion.** It runs your deletion and opens the store again. Every row that's still there is a problem.

**Relationships** are checked in the export as well, by taking the link away. Both sides of a relationship are the same link, so you see it once.

## Leave something out

Say what, and why. The reason is there for whoever reads the test next.

```swift
try await check.checkExport(leavingOut: [
    .field(\Note.searchText, because: "Built from the title and the text"),
    .model(CachedImage.self, because: "Downloaded again when needed")
]) { … }
```

An exemption that isn't needed fails the test too, so old ones don't pile up.

## Keep a row, but reset it

Some apps keep one row, such as a profile, and clear its fields. Name that model, and its fields are checked instead.

```swift
try await check.checkDeletion(resettingInPlace: [Profile.self]) { … }
```

```
The deletion check found 1 problem:
- Profile.email is missing from the deletion: the row was kept, and so was this value
```

It runs your deletion twice, from different starting values. A field that keeps its value both times wasn't cleared.

## Fields that need samples

EveryField knows how to change text, numbers, dates, `Bool`, `Data`, `UUID`, `URL`, enums that are `CaseIterable`, and optionals, arrays and sets of those. For your own types, give it two different values:

```swift
FieldCheck(models: AppSchema.models, samples: [
    .values(\Visit.place, Place(name: "Park"), Place(name: "Beach")),
    .values(\Visit.kindRaw, "walk", "run")
]) { … }
```

Do the same for text, numbers or `Data` that only accept some values, such as an enum's raw value or encoded JSON. Without samples, EveryField tries values your app doesn't know.

A field that's private has no key path in your tests, so name it instead: `.values("kindRaw", of: Visit.self, "walk", "run")`. Exemptions work the same way.

## What it can't do

- **It only sees SwiftData.** `UserDefaults`, files, the keychain, your server and iCloud aren't checked.
- **It can't judge how good the export is.** A field counts when its value changes something in the export. That can be a shortened or rounded value, or one that appears somewhere else.
- **It checks your own types as a whole.** If a field holds a `Place` with a name and a latitude, it won't notice that only the name is exported.
- **It only tests the rows you give it.** If your export skips some rows, such as drafts, that won't show.
- **It doesn't check relationships after deletion**, and it can't see values that SwiftData keeps in its history with `.preserveValueOnDeletion`.
- **It needs an export with stable keys.** JSON, CSV and other text work. For a zip file, return the file inside it.
- **It can't tell who wrote a file.** If your export always writes to the same file, don't run two export tests at the same time, or they may read each other's.
- **It isn't legal advice.** Passing doesn't mean that you comply with GDPR or any other law.

To write to every field, including `private(set)` ones, it reads SwiftData's `schemaMetadata` with `Mirror`. Apple doesn't document what's in there. If that changes, the test fails and says it couldn't read the fields. It won't pass by mistake.

## Requirements

Swift 6, on macOS 14, iOS 17, tvOS 17, watchOS 10, visionOS 1 or later.

## License

[MIT](LICENSE)
