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
    /// `DROP DATABASE`: the database that is gone, as written.
    public let droppedDatabase: ServerDatabase?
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
        let mentioned = SQLMentionedNames(tokens: tokens, lexer: lexer, currentCatalog: currentCatalog, currentDatabase: currentDatabase)
        let database = DatabaseStatement(tokens: tokens, lexer: lexer, currentCatalog: currentCatalog)
        droppedDatabase = database?.isDrop == true ? database?.database : nil
        databases = mentioned.databases.union([database?.database?.path].compactMap { $0 })
        tables = mentioned.tables
    }

    private static func changesDatabaseList(_ words: [String], isRenamed: Bool) -> Bool {
        guard words.count >= 2, words[1] == "DATABASE" || words[1] == "SCHEMA" else { return false }
        return ["CREATE", "DROP", "RECOVER"].contains(words[0]) || (words[0] == "ALTER" && isRenamed)
    }

    private static func contains(_ word: String, _ tokens: [SQLToken], _ lexer: SQLLexer) -> Bool {
        tokens.contains { (token: SQLToken) -> Bool in token.kind == .keyword && lexer.text(of: token).uppercased() == word }
    }
}

/// `CREATE`, `ALTER`, `DROP` or `RECOVER` `DATABASE` (`SCHEMA`), and the database it names, if it does.
private struct DatabaseStatement {
    let isDrop: Bool
    let database: ServerDatabase?

    /// From a statement's tokens without its comments; `nil` for any other statement.
    init?(tokens: [SQLToken], lexer: SQLLexer, currentCatalog: String) {
        func word(_ index: Int) -> String {
            guard index < tokens.count, tokens[index].kind == .keyword || tokens[index].kind == .identifier else { return "" }
            return lexer.text(of: tokens[index]).uppercased()
        }
        func name(_ index: Int) -> String? {
            guard index < tokens.count, SQLMentionedNames.isName(tokens[index], lexer) else { return nil }
            let value = lexer.identifierValue(of: tokens[index])
            return value.isEmpty ? nil : value
        }
        guard ["CREATE", "ALTER", "DROP", "RECOVER"].contains(word(0)), ["DATABASE", "SCHEMA"].contains(word(1)) else { return nil }
        isDrop = word(0) == "DROP"
        var index = 2
        if word(index) == "IF" {
            index += 1
            while ["NOT", "EXISTS"].contains(word(index)) { index += 1 }
        }
        guard let first = name(index) else {
            database = nil
            return
        }
        // `lake.crm`
        if index + 1 < tokens.count, SQLMentionedNames.isDot(tokens[index + 1], lexer), let second = name(index + 2) {
            database = ServerDatabase(catalog: first, name: second)
        } else {
            database = ServerDatabase(catalog: currentCatalog, name: first)
        }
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
