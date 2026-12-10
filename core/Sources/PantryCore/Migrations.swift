import Foundation

/// One numbered, immutable step in the database's history.
///
/// Migrations are the ledger idea applied to the schema itself: you never
/// overwrite the shape of the database, you append a change, and the current
/// shape is whatever replaying them in order produces. Same reasoning as
/// ADR 003 — the history is the truth, the current state is derived.
public struct Migration: Sendable {
    public let version: Int
    public let name: String
    public let sql: String

    /// A migration that rebuilds a table other tables point at starts with
    /// this line, and is run with foreign keys off (see
    /// `applyWithForeignKeysOff`). Opt-in, because every other migration is
    /// safer with the keys on.
    public static let foreignKeysOffMarker = "-- pantry:foreign-keys-off"

    public var turnsForeignKeysOff: Bool {
        sql.hasPrefix(Self.foreignKeysOffMarker)
    }
}

public enum Migrations {

    public enum Failure: Error, CustomStringConvertible {
        case bundleMissing
        case unnumbered(String)
        case duplicate(Int)
        case databaseIsNewerThanApp(database: Int, app: Int)
        case backupFailed(String)
        case foreignKeyCheckFailed(version: Int, problems: Int)

        public var description: String {
            switch self {
            case .bundleMissing:
                return "no migrations found in the package bundle"
            case .unnumbered(let file):
                return "migration '\(file)' does not start with a version number"
            case .duplicate(let version):
                return "two migrations claim version \(version)"
            case .databaseIsNewerThanApp(let database, let app):
                return """
                    this database is at schema version \(database) but this build \
                    only knows about \(app). It was written by a newer version of \
                    the app; opening it now risks corrupting data.
                    """
            case .foreignKeyCheckFailed(let version, let problems):
                return """
                    migration \(version) would have left \(problems) row(s) pointing \
                    at nothing, so it was rolled back and the database is unchanged
                    """
            case .backupFailed(let reason):
                return """
                    Couldn't save a backup of your pantry before updating it, so \
                    nothing was changed. This usually means the phone is low on \
                    storage — free up some space and open the app again. \
                    (\(reason))
                    """
            }
        }
    }

    /// Every migration the app carries, in ascending order.
    ///
    /// Loaded from the package's resource bundle rather than from disk, so the
    /// same code path works in a command-line tool and inside an app sandbox
    /// on a phone, where the repository does not exist.
    public static func all() throws -> [Migration] {
        guard let urls = Bundle.module.urls(
            forResourcesWithExtension: "sql", subdirectory: "Migrations"
        ), !urls.isEmpty else {
            throw Failure.bundleMissing
        }

        var migrations: [Migration] = []
        var seen: Set<Int> = []

        for url in urls {
            let file = url.deletingPathExtension().lastPathComponent  // 001_initial_schema
            let digits = file.prefix { $0.isNumber }
            guard let version = Int(digits), version > 0 else {
                throw Failure.unnumbered(file)
            }
            guard seen.insert(version).inserted else {
                throw Failure.duplicate(version)
            }
            migrations.append(
                Migration(
                    version: version,
                    name: String(file.dropFirst(digits.count)).drop(while: { $0 == "_" }).description,
                    sql: try String(contentsOf: url, encoding: .utf8)
                )
            )
        }

        return migrations.sorted { $0.version < $1.version }
    }

    /// The version a fully migrated database ends up at.
    public static func latestVersion() throws -> Int {
        try all().last?.version ?? 0
    }
}

extension Database {

    /// SQLite keeps a spare integer in every database file for exactly this.
    /// A brand new file reads 0, which is why migrations are numbered from 1.
    public var schemaVersion: Int {
        get throws {
            let rows = try query("PRAGMA user_version")
            return Int(rows.first?.int("user_version") ?? 0)
        }
    }

    /// Brings the database up to date and returns whatever it actually ran.
    ///
    /// Applies only migrations newer than the version already recorded, so a
    /// fresh install runs all of them, a partially upgraded one runs the
    /// remainder, and an up-to-date one runs nothing and returns [].
    ///
    /// `through` stops at a version, the way an older build would have left
    /// the file; tests use it to build a database from before a migration.
    /// `backupDirectory` is where the pre-migration copy goes, and defaults
    /// to the database's own folder.
    @discardableResult
    public func migrate(through target: Int? = nil, backupDirectory: URL? = nil) throws -> [Migration] {
        let available = try Migrations.all()
        let latest = available.last?.version ?? 0
        let current = try schemaVersion

        // A database written by a newer build of the app. Refusing loudly is
        // the only safe move: this build cannot know what that version changed,
        // and guessing means corrupting data the user cannot get back.
        guard current <= latest else {
            throw Migrations.Failure.databaseIsNewerThanApp(database: current, app: latest)
        }

        let pending = available.filter { $0.version > current && $0.version <= (target ?? latest) }
        guard !pending.isEmpty else { return [] }

        // A copy of the file as it was, before anything touches it. Only a
        // database that already has a schema has anything to lose — version
        // 0 is a file created a moment ago — and a failed copy stops the
        // migration: changing someone's pantry without a way back is the one
        // outcome worse than not opening it.
        if current > 0 {
            try backUp(atVersion: current, into: backupDirectory)
        }

        var applied: [Migration] = []
        for migration in pending {
            if migration.turnsForeignKeysOff {
                try applyWithForeignKeysOff(migration)
            } else {
                // The schema change and the version bump go in ONE
                // transaction, and each migration gets its own, committed
                // before the next begins. If a migration fails halfway, both
                // roll back together — otherwise the database could end up
                // half-changed while claiming to be a version it is not,
                // which is unrecoverable without a backup.
                try transaction {
                    try executeScript(migration.sql)
                    // PRAGMA takes no bound parameters, so this is
                    // interpolated. Safe: the value is an Int read from our
                    // own filenames.
                    try executeScript("PRAGMA user_version = \(migration.version)")
                }
            }
            applied.append(migration)
        }
        return applied
    }

    /// SQLite's twelve-step table rebuild, for a migration that replaces a
    /// table other tables point at (ADR 009, addendum 2).
    ///
    /// `DROP TABLE` on a parent runs an implicit `DELETE` first, and with
    /// foreign keys on that DELETE fires every `ON DELETE CASCADE` pointing
    /// at it — `recipe_ingredient` would lose every row. `PRAGMA
    /// defer_foreign_keys` does not help: it defers the *checks*, never the
    /// *actions*. So the keys go off, which only works outside a transaction
    /// (inside one the PRAGMA is silently ignored) — hence the previous
    /// migration has committed by the time this runs. What the keys would
    /// have caught is then checked by hand before committing: any orphan and
    /// the whole migration rolls back. They come back on whatever happens.
    private func applyWithForeignKeysOff(_ migration: Migration) throws {
        try run("PRAGMA foreign_keys = OFF")
        defer { _ = try? run("PRAGMA foreign_keys = ON") }
        try transaction {
            try executeScript(migration.sql)
            let orphans = try query("PRAGMA foreign_key_check")
            guard orphans.isEmpty else {
                throw Migrations.Failure.foreignKeyCheckFailed(
                    version: migration.version, problems: orphans.count)
            }
            try executeScript("PRAGMA user_version = \(migration.version)")
        }
    }

    /// How many pre-migration copies to keep. Each is a whole copy of the
    /// pantry, so they cannot be allowed to pile up one per version forever.
    static let backupsKept = 2

    /// Copies the database to `<name>-v<version>.bak.sqlite` beside it.
    ///
    /// `VACUUM INTO` writes a clean, complete copy through SQLite itself, so
    /// it is consistent even mid-session, and it runs outside any
    /// transaction — which is why it happens before the migrations start.
    ///
    /// Two traps, both handled here. The target is an absolute path: a
    /// relative one resolves against the process's working directory, which
    /// on iOS is not the app's folder. And `VACUUM INTO` refuses a file that
    /// already exists, so a copy of the same version is removed first —
    /// otherwise a migration that failed once could never be retried.
    func backUp(atVersion version: Int, into directory: URL? = nil) throws {
        guard path != ":memory:", !path.isEmpty, !path.hasPrefix("file::memory:") else { return }

        let file = URL(fileURLWithPath: path)
        let folder = directory ?? file.deletingLastPathComponent()
        let stem = file.deletingPathExtension().lastPathComponent
        let target = folder.appendingPathComponent("\(stem)-v\(version).bak.sqlite")

        do {
            try? FileManager.default.removeItem(at: target)
            try run("VACUUM INTO ?", [.text(target.path)])
        } catch {
            throw Migrations.Failure.backupFailed("\(error)")
        }

        // Keep the newest few, by version. A failure to tidy up is not a
        // reason to stop the migration — the copy that matters exists.
        let prefix = "\(stem)-v"
        let suffix = ".bak.sqlite"
        let older = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .compactMap { name -> (Int, String)? in
                guard name.hasPrefix(prefix), name.hasSuffix(suffix),
                      let number = Int(name.dropFirst(prefix.count).dropLast(suffix.count))
                else { return nil }
                return (number, name)
            }
            .sorted { $0.0 > $1.0 }
            .dropFirst(Self.backupsKept)
        for (_, name) in older {
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(name))
        }
    }
}
