import Foundation
import StarRocksKit

/// What a DDL statement may have changed, for the completion schema cache: every database it names (and the current
/// one), and every name it uses as a table. Over-approximates: a column name becomes a "table" that is not cached, and
/// `t.c` names a "database" `t` that the caller does not know; dropping or reloading those costs nothing.
public struct SchemaChange: Sendable, Equatable {
    public let databases: Set<DatabasePath>
    public let tables: Set<TableKey>
    /// `CREATE`/`DROP`/`RECOVER DATABASE` (or `SCHEMA`), or a renamed one: a list of databases changed.
    public let changesDatabaseList: Bool
    /// `CREATE EXTERNAL CATALOG`, `DROP CATALOG`: the list of catalogs changed.
    public let changesCatalogList: Bool

    /// `currentCatalog` and `currentDatabase` are the session's: names without a catalog or database are theirs.
    public init(sql: String, currentCatalog: String = SQLText.defaultCatalog, currentDatabase: String?) {
        let lexer = SQLLexer(sql)
        let tokens = lexer.tokens().filter { $0.kind != .comment }
        let words = tokens.prefix(3).map { (token: SQLToken) -> String in
            token.kind == .keyword || token.kind == .identifier ? lexer.text(of: token).uppercased() : ""
        }
        changesDatabaseList = Self.changesDatabaseList(words, isRenamed: Self.contains("RENAME", tokens, lexer))
        changesCatalogList = words.contains("CATALOG") && (words.first == "CREATE" || words.first == "DROP")
        var databases = Set<DatabasePath>()
        var tables = Set<TableKey>()
        let current = currentDatabase.flatMap { $0.isEmpty ? nil : DatabasePath(catalog: currentCatalog, database: $0) }
        if let current { databases.insert(current) }
        for parts in Self.names(tokens, lexer) {
            let table = parts[parts.count - 1]
            if parts.count >= 3 {
                let key = TableKey(catalog: parts[parts.count - 3], database: parts[parts.count - 2], table: table)
                databases.insert(key.databasePath)
                tables.insert(key)
            } else if parts.count == 2 {
                let key = TableKey(catalog: currentCatalog, database: parts[0], table: table)
                databases.insert(key.databasePath)
                tables.insert(key)
            } else if let current {
                tables.insert(TableKey(catalog: current.catalog, database: current.database, table: table))
            }
        }
        self.databases = databases
        self.tables = tables
    }

    private static func changesDatabaseList(_ words: [String], isRenamed: Bool) -> Bool {
        guard words.count >= 2, words[1] == "DATABASE" || words[1] == "SCHEMA" else { return false }
        return ["CREATE", "DROP", "RECOVER"].contains(words[0]) || (words[0] == "ALTER" && isRenamed)
    }

    private static func contains(_ word: String, _ tokens: [SQLToken], _ lexer: SQLLexer) -> Bool {
        tokens.contains { (token: SQLToken) -> Bool in token.kind == .keyword && lexer.text(of: token).uppercased() == word }
    }

    /// Every name of the statement with its qualifiers, unquoted, as written.
    private static func names(_ tokens: [SQLToken], _ lexer: SQLLexer) -> [[String]] {
        func isName(_ token: SQLToken) -> Bool {
            switch token.kind {
            case .identifier, .quotedIdentifier: true
            case .keyword: !SQLKeywords.reserved.contains(lexer.text(of: token).uppercased())
            default: false
            }
        }
        func isDot(_ token: SQLToken) -> Bool { token.kind == .punctuation && lexer.units[token.range.lowerBound] == 0x2E }
        var names: [[String]] = []
        var index = 0
        while index < tokens.count {
            guard isName(tokens[index]) else {
                index += 1
                continue
            }
            var parts = [lexer.identifierValue(of: tokens[index])]
            index += 1
            while index + 1 < tokens.count, isDot(tokens[index]), isName(tokens[index + 1]) {
                parts.append(lexer.identifierValue(of: tokens[index + 1]))
                index += 2
            }
            names.append(parts)
        }
        return names
    }
}

/// How long completion trusts cached schema, and how long it leaves a failed load alone.
public enum SchemaCachePolicy {
    /// Object lists and columns older than this are reloaded in the background (tables created by migrations or
    /// other clients appear without a manual refresh).
    public static let maxAge: TimeInterval = 300
    /// A database whose object list failed to load (no privilege, gone) is not asked again on every key.
    public static let failureBackoff: TimeInterval = 60

    public static func isStale(loadedAt: Date, now: Date) -> Bool {
        now.timeIntervalSince(loadedAt) > maxAge
    }

    public static func mayRetry(failedAt: Date?, now: Date) -> Bool {
        guard let failedAt else { return true }
        return now.timeIntervalSince(failedAt) > failureBackoff
    }
}
