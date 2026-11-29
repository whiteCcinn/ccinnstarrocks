import Foundation
import StarRocksKit

/// The names a SQL text may use as databases and tables, found by lexing only. Over-approximates: a column becomes a
/// "table" and an alias a "database"; callers look the names up in what the server lists.
public struct SQLMentionedNames: Sendable, Equatable {
    /// Includes the current database.
    public private(set) var databases: Set<DatabasePath>
    public private(set) var tables: Set<TableKey>

    /// Names without a catalog or database are `currentCatalog`'s and `currentDatabase`'s. Reads at most the first
    /// `maxLength` UTF-16 units of `sql`.
    public init(sql: String, currentCatalog: String = SQLText.defaultCatalog, currentDatabase: String?, maxLength: Int = .max) {
        let text = maxLength == .max ? sql : String(decoding: sql.utf16.prefix(max(0, maxLength)), as: UTF16.self)
        let lexer = SQLLexer(text)
        self.init(tokens: lexer.tokens().filter { $0.kind != .comment }, lexer: lexer, currentCatalog: currentCatalog, currentDatabase: currentDatabase)
    }

    /// From a text's tokens without its comments.
    init(tokens: [SQLToken], lexer: SQLLexer, currentCatalog: String, currentDatabase: String?) {
        databases = []
        tables = []
        let current = currentDatabase.flatMap { $0.isEmpty ? nil : $0 }
        if let current { databases.insert(DatabasePath(catalog: currentCatalog, database: current)) }
        var index = 0
        while index < tokens.count {
            guard Self.isName(tokens[index], lexer) else {
                index += 1
                continue
            }
            // The last four parts say it all: catalog, database, table, column.
            var parts = [lexer.identifierValue(of: tokens[index])]
            index += 1
            while index + 1 < tokens.count, Self.isDot(tokens[index], lexer), Self.isName(tokens[index + 1], lexer) {
                parts.append(lexer.identifierValue(of: tokens[index + 1]))
                if parts.count > 4 { parts.removeFirst() }
                index += 2
            }
            // `crm.` or `lake.web.` at the cursor names a database before it names a table.
            if index < tokens.count, Self.isDot(tokens[index], lexer) { insertDatabase(parts, catalog: currentCatalog) }
            insert(parts, catalog: currentCatalog, database: current)
        }
    }

    private mutating func insert(_ parts: [String], catalog: String, database: String?) {
        switch parts.count {
        case 1:
            if let database { tables.insert(TableKey(catalog: catalog, database: database, table: parts[0])) }
        case 2:
            insert(catalog: catalog, database: parts[0], table: parts[1])
        case 3:
            insert(catalog: parts[0], database: parts[1], table: parts[2])
            // `shop.orders.id` also names the table `shop.orders`.
            insert(catalog: catalog, database: parts[0], table: parts[1])
        default:
            insert(catalog: parts[0], database: parts[1], table: parts[2])
        }
    }

    private mutating func insertDatabase(_ parts: [String], catalog: String) {
        switch parts.count {
        case 1: databases.insert(DatabasePath(catalog: catalog, database: parts[0]))
        case 2: databases.insert(DatabasePath(catalog: parts[0], database: parts[1]))
        default: break
        }
    }

    private mutating func insert(catalog: String, database: String, table: String) {
        let key = TableKey(catalog: catalog, database: database, table: table)
        databases.insert(key.databasePath)
        tables.insert(key)
    }

    static func isName(_ token: SQLToken, _ lexer: SQLLexer) -> Bool {
        switch token.kind {
        case .identifier, .quotedIdentifier: true
        case .keyword: !SQLKeywords.reserved.contains(lexer.text(of: token).uppercased())
        default: false
        }
    }

    static func isDot(_ token: SQLToken, _ lexer: SQLLexer) -> Bool {
        token.kind == .punctuation && lexer.units[token.range.lowerBound] == 0x2E
    }
}
