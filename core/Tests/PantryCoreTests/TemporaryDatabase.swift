import Foundation
import PantryCore

/// A throwaway database on a path nobody else will use, deleted afterwards.
///
/// Tests run in parallel under Swift Testing, so a fixed filename would have
/// two suites writing to one file and failing in ways that depend on timing.
/// The UUID is not decoration.
func withTemporaryDatabase<T>(_ body: (Database) throws -> T) throws -> T {
    let path = NSTemporaryDirectory() + "pantry-test-\(UUID().uuidString).db"
    defer { try? FileManager.default.removeItem(atPath: path) }
    return try body(try Database(path: path))
}

/// A fixture file shipped with the tests: SQL as an older build wrote it.
///
/// Here rather than in a suite because this file imports PantryCore without
/// `@testable`, so `Bundle.module` can only mean the test bundle — in a file
/// with `@testable import`, PantryCore's own `Bundle.module` is visible too
/// and the name is ambiguous.
func fixtureSQL(_ name: String) throws -> String {
    guard let url = Bundle.module.url(forResource: name, withExtension: "sql",
                                      subdirectory: "Fixtures") else {
        throw CocoaError(.fileNoSuchFile)
    }
    return try String(contentsOf: url, encoding: .utf8)
}

extension Database {

    /// A product inserted directly, for tests that need one without going
    /// through capture — with the ingredient every product must have since
    /// migration 007 (ADR 013). Named after the product, as capture would.
    @discardableResult
    func insertTestProduct(_ name: String, brand: String? = nil,
                           baseUnit: String? = "g",
                           shelfLifeClass: String? = nil,
                           ingredient: String? = nil) throws -> Int64 {
        let food = ingredient ?? name
        let key = NameKey.normalize(food)
        try run("INSERT OR IGNORE INTO ingredient (name, name_key) VALUES (?, ?)",
                [.text(food), .text(key)])
        let ingredientId = try query("SELECT id FROM ingredient WHERE name_key = ?",
                                     [.text(key)]).first?.int("id") ?? 0
        return try run("""
            INSERT INTO product (canonical_name, brand, base_unit, shelf_life_class, ingredient_id)
            VALUES (?, ?, ?, ?, ?)
            """,
            [.text(name), brand.map { SQLValue.text($0) } ?? .null,
             baseUnit.map { SQLValue.text($0) } ?? .null,
             shelfLifeClass.map { SQLValue.text($0) } ?? .null,
             .int(ingredientId)])
    }
}
