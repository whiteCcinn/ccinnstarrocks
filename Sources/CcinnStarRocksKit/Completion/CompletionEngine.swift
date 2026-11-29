import Foundation
import StarRocksKit

/// Context-aware SQL completion (design D6). Pure and synchronous; callers run it off the main actor.
public enum CompletionEngine {
    /// Above the number of functions and keywords, so an unfiltered list still reaches the keywords after them.
    public static let defaultLimit = 500

    enum Context: Equatable {
        case statementStart
        case showTarget
        case tableName(materializedViewsOnly: Bool)
        case afterTableReference
        case database
        /// After a statement-leading `EXPLAIN`/`DESC`/`DESCRIBE`: a table, or the statement to explain.
        case explainTarget
        case expression

        /// Only a table, database or catalog name can follow, so the list is worth offering before anything is typed.
        var expectsObjectName: Bool {
            switch self {
            case .tableName, .database, .explainTarget: true
            case .statementStart, .showTarget, .afterTableReference, .expression: false
            }
        }
    }

    /// The name being completed: the token at the cursor, or an empty name at the cursor.
    struct NameAtCursor {
        var replacementRange: Range<Int>
        var prefix: String
        var isQuoted: Bool
        /// A number (`2024`): a name only where a name must follow.
        var isNumber: Bool
    }

    /// What the schema must still load for the list to be complete.
    struct MissingSchema {
        var columns: [TableKey] = []
        var databases: [DatabasePath] = []
        var catalogs: [String] = []
    }

    /// A table reference in scope: a base table (database + name) or a derived table/CTE with known columns.
    typealias ScopeTable = SQLTableReference

    public static func complete(text: String, cursor: Int, schema: SchemaSnapshot, limit: Int = defaultLimit) -> CompletionResult {
        complete(CompletionRequest(text: text, cursor: cursor), schema: schema, limit: limit)
    }

    public static func complete(_ request: CompletionRequest, schema: SchemaSnapshot, options: CompletionOptions = CompletionOptions(),
                                limit: Int = defaultLimit) -> CompletionResult {
        let lexer = SQLLexer(request.text, dollarQuotedBlocks: options.dollarQuotedBlocks)
        let cursor = max(0, min(request.cursor, lexer.units.count))
        let allTokens = lexer.tokens()

        // Restrict to the statement around the cursor.
        let isSemicolon: (SQLToken) -> Bool = { $0.kind == .punctuation && lexer.units[$0.range.lowerBound] == 0x3B }
        let statementStart = allTokens.last { isSemicolon($0) && $0.range.upperBound <= cursor }?.range.upperBound ?? 0
        let statementEnd = allTokens.first { isSemicolon($0) && $0.range.lowerBound >= cursor }?.range.lowerBound ?? lexer.units.count
        let tokens = allTokens.filter { $0.range.lowerBound >= statementStart && $0.range.upperBound <= statementEnd }

        // No completion inside strings or comments.
        if let enclosing = tokens.first(where: { $0.range.lowerBound < cursor && cursor < $0.range.upperBound }),
           enclosing.kind == .string || enclosing.kind == .comment {
            return .empty(at: cursor)
        }
        if let ending = tokens.last(where: { $0.range.upperBound == cursor }) {
            if ending.kind == .comment, lexer.text(of: ending).hasPrefix("--") || lexer.isUnterminated(ending) {
                return .empty(at: cursor)
            }
            if ending.kind == .string, lexer.isUnterminated(ending) { return .empty(at: cursor) }
        }
        guard let name = nameAtCursor(tokens: tokens, cursor: cursor, lexer: lexer) else { return .empty(at: cursor) }

        let replacementStart = name.replacementRange.lowerBound
        let before = tokens.filter { $0.range.upperBound <= replacementStart && $0.kind != .comment }
        let significant = tokens.filter { $0.kind != .comment }
        let scope = SQLTableReferences.references(tokens: significant, lexer: lexer)

        let candidates: [CompletionItem]
        var missing = MissingSchema()
        var expectsObjectName = false
        var allowsNumericName = true
        if let last = before.last, isDot(last, lexer) {
            candidates = memberCandidates(qualifier: qualifierChain(before: before, lexer: lexer), scope: scope, schema: schema, missing: &missing)
        } else {
            let context = clauseContext(before: before, lexer: lexer)
            if name.isNumber, !context.expectsObjectName { return .empty(at: cursor) }
            let ctes = SQLTableReferences.commonTableNames(tokens: significant, lexer: lexer)
            candidates = contextCandidates(context, scope: scope, ctes: ctes, schema: schema, missing: &missing)
            expectsObjectName = context.expectsObjectName
            allowsNumericName = context.expectsObjectName
        }
        let pool = CompletionPool(candidates)
        return CompletionResult(replacementRange: name.replacementRange, prefix: name.prefix,
                                items: CompletionRanking.rank(pool, prefix: name.prefix, limit: limit, quoted: name.isQuoted),
                                missingColumns: missing.columns, missingDatabases: missing.databases, missingCatalogs: missing.catalogs,
                                autoOpen: expectsObjectName ? .immediately : .whenTyping,
                                isQuoted: name.isQuoted, allowsNumericName: allowsNumericName, pool: pool)
    }

    /// The name token the cursor is in or just after (whole token replaced, the part before the cursor matched), an
    /// empty name at the cursor when there is none, `nil` where no name can be typed (`1.5|`, `@var|`).
    static func nameAtCursor(tokens: [SQLToken], cursor: Int, lexer: SQLLexer) -> NameAtCursor? {
        guard let token = tokens.last(where: { $0.range.lowerBound < cursor && cursor <= $0.range.upperBound && $0.kind != .comment })
        else { return NameAtCursor(replacementRange: cursor..<cursor, prefix: "", isQuoted: false, isNumber: false) }
        let start = token.range.lowerBound
        switch token.kind {
        case .identifier, .keyword:
            return NameAtCursor(replacementRange: token.range, prefix: lexer.text(in: start..<cursor), isQuoted: false, isNumber: false)
        case .quotedIdentifier:
            // Right after the closing back-quote, the prefix is the whole (unescaped) name.
            let isWhole = cursor == token.range.upperBound && cursor - start >= 2 && !lexer.isUnterminated(token)
            let prefix = isWhole ? lexer.identifierValue(of: token)
                : lexer.text(in: (start + 1)..<cursor).replacingOccurrences(of: "``", with: "`")
            return NameAtCursor(replacementRange: token.range, prefix: prefix, isQuoted: true, isNumber: false)
        case .number:
            // StarRocks names may start with digits (`2024_report`); the lexer has them as numbers.
            guard lexer.units[token.range].allSatisfy(SQLLexer.isIdentifierPart) else { return nil }
            let prefix = lexer.text(in: start..<cursor)
            return NameAtCursor(replacementRange: token.range, prefix: prefix, isQuoted: false, isNumber: CompletionResult.isNumber(prefix))
        case .variable:
            return nil
        case .punctuation, .operator, .string, .comment:
            return NameAtCursor(replacementRange: cursor..<cursor, prefix: "", isQuoted: false, isNumber: false)
        }
    }

    // MARK: Scope analysis

    static func isDot(_ token: SQLToken, _ lexer: SQLLexer) -> Bool {
        token.kind == .punctuation && lexer.units[token.range.lowerBound] == 0x2E
    }

    static func isName(_ token: SQLToken) -> Bool {
        token.kind == .identifier || token.kind == .quotedIdentifier || token.kind == .keyword
    }

    /// `a.b.` before the cursor → ["a", "b"].
    static func qualifierChain(before: [SQLToken], lexer: SQLLexer) -> [String] {
        var parts: [String] = []
        var index = before.count - 1
        while index >= 1, isDot(before[index], lexer), isName(before[index - 1]),
              before[index - 1].range.upperBound == before[index].range.lowerBound {
            parts.insert(lexer.identifierValue(of: before[index - 1]), at: 0)
            index -= 2
        }
        return parts
    }

    // MARK: Clause context

    static func clauseContext(before: [SQLToken], lexer: SQLLexer) -> Context {
        guard !before.isEmpty else { return .statementStart }
        let words = before.map { $0.kind == .keyword ? lexer.text(of: $0).uppercased() : "" }
        let firstWord = words.first ?? ""
        let lastText = lexer.text(of: before[before.count - 1]).uppercased()

        if lastText == "SHOW" { return .showTarget }
        if lastText == "USE" || (lastText == "CATALOG" && words.count >= 2 && words[words.count - 2] == "SET") { return .database }
        if words.suffix(2) == ["MATERIALIZED", "VIEW"] { return .tableName(materializedViewsOnly: true) }
        if before.count == 1, ["EXPLAIN", "DESC", "DESCRIBE"].contains(firstWord) { return .explainTarget }

        // Walk back within the current parenthesis level to the nearest clause keyword.
        var depth = 0
        var distance = 0
        var sawComma = false
        for index in stride(from: before.count - 1, through: 0, by: -1) {
            let token = before[index]
            let text = lexer.text(of: token)
            if token.kind == .punctuation {
                if text == ")" { depth += 1 }
                if text == "(" {
                    if depth == 0 { return .expression } // inside a function call or subquery start
                    depth -= 1
                }
                if depth == 0, text == ",", distance == 0 { sawComma = true }
            }
            guard depth == 0 else { continue }
            let word = words[index]
            switch word {
            case "DESC" where index > 0, "DESCRIBE" where index > 0:
                break // `ORDER BY x DESC`: a sort direction; only a statement-leading DESC describes a table.
            case "FROM" where firstWord == "SHOW":
                let lowered = words.joined(separator: " ")
                return lowered.contains("TABLES") || lowered.contains("ROUTINE") || lowered.contains("LOAD") || lowered.contains("ALTER")
                    ? .database : .tableName(materializedViewsOnly: false)
            case "FROM" where SQLTableReferences.callsWithFrom.contains(enclosingCall(before: before, at: index, lexer: lexer) ?? ""):
                return .expression // `EXTRACT(YEAR FROM |`
            case "ON" where namesTableAfterOn(firstWord: firstWord, words: words, tokens: before, at: index):
                return distance == 0 ? .tableName(materializedViewsOnly: false) : .expression // `CREATE INDEX i ON |`, `GRANT SELECT ON |`
            case "FROM", "JOIN", "UPDATE", "INTO", "TABLE", "DESC", "DESCRIBE", "OVERWRITE":
                if distance == 0 || sawComma { return .tableName(materializedViewsOnly: false) }
                return word == "UPDATE" || word == "INTO" || word == "TABLE" ? .expression : .afterTableReference
            case "SELECT", "WHERE", "ON", "HAVING", "BY", "SET", "AND", "OR", "NOT", "WHEN", "THEN", "ELSE", "CASE",
                 "DISTINCT", "IN", "LIKE", "BETWEEN", "IS", "USING", "OVER", "PARTITION", "VALUES":
                return .expression
            case "USE":
                return .database
            default:
                break
            }
            if token.kind == .operator { return .expression }
            if token.kind != .punctuation || text != "." { distance += 1 }
        }
        return .expression
    }

    /// `ON` at `words[index]` names a table in `CREATE/DROP INDEX name ON` and in `GRANT`/`REVOKE`; elsewhere (a join) it
    /// does not.
    static func namesTableAfterOn(firstWord: String, words: [String], tokens: [SQLToken], at index: Int) -> Bool {
        switch firstWord {
        case "GRANT", "REVOKE":
            return true
        case "CREATE", "DROP":
            return index >= 2 && isName(tokens[index - 1]) && words[index - 2] == "INDEX"
        default:
            return false
        }
    }

    /// The call whose parentheses enclose `before[index]` (upper-cased), if they belong to a call.
    static func enclosingCall(before: [SQLToken], at index: Int, lexer: SQLLexer) -> String? {
        var depth = 0
        var position = index - 1
        while position >= 0 {
            let token = before[position]
            if token.kind == .punctuation {
                let text = lexer.text(of: token)
                if text == ")" { depth += 1 }
                if text == "(" {
                    if depth == 0 {
                        guard position > 0, isName(before[position - 1]) else { return nil }
                        return lexer.text(of: before[position - 1]).uppercased()
                    }
                    depth -= 1
                }
            }
            position -= 1
        }
        return nil
    }

    // MARK: Candidates

    static func memberCandidates(qualifier: [String], scope: [ScopeTable], schema: SchemaSnapshot, missing: inout MissingSchema) -> [CompletionItem] {
        guard let head = qualifier.first else { return [] }
        switch qualifier.count {
        case 1:
            // Precedence: explicit alias, database, the current database's table over a catalog of that name, catalog, any
            // other table of the statement. (`FROM lake.|` itself reads as a table `lake`.)
            if let table = scope.first(where: { $0.alias?.caseInsensitiveCompare(head) == .orderedSame }) {
                return columnCandidates(of: [table], schema: schema, missing: &missing)
            }
            if schema.isDatabase(head) {
                return objectCandidates(database: head, catalog: schema.currentCatalog, schema: schema, missing: &missing)
            }
            let isCurrentTable = schema.currentDatabase.map { schema.object(named: head, in: $0) != nil } ?? false
            if schema.isCatalog(head), !isCurrentTable {
                return databaseCandidates(catalog: head, schema: schema, missing: &missing)
            }
            if let table = scope.first(where: { $0.alias == nil && $0.table.caseInsensitiveCompare(head) == .orderedSame }) {
                return columnCandidates(of: [table], schema: schema, missing: &missing)
            }
            if let current = schema.currentDatabase, isCurrentTable {
                return columnCandidates(of: [ScopeTable(alias: nil, database: current, table: head, derivedColumns: nil)], schema: schema,
                                        missing: &missing)
            }
            return []
        case 2 where schema.isCatalog(head):
            return objectCandidates(database: qualifier[1], catalog: head, schema: schema, missing: &missing)
        default:
            let catalog = qualifier.count >= 3 ? qualifier[qualifier.count - 3] : nil
            let table = ScopeTable(alias: nil, catalog: catalog, database: qualifier[qualifier.count - 2],
                                   table: qualifier[qualifier.count - 1], derivedColumns: nil)
            return columnCandidates(of: [table], schema: schema, missing: &missing)
        }
    }

    /// What may follow a statement-leading `EXPLAIN`/`DESC`/`DESCRIBE` besides a table.
    static let explainableStatements = ["SELECT", "WITH", "INSERT INTO", "UPDATE", "DELETE FROM", "ANALYZE", "COSTS", "VERBOSE", "LOGICAL"]

    static func contextCandidates(_ context: Context, scope: [ScopeTable], ctes: [String], schema: SchemaSnapshot,
                                  missing: inout MissingSchema) -> [CompletionItem] {
        switch context {
        case .statementStart:
            return SQLKeywords.statementStarters.map(keywordItem)
        case .showTarget:
            return SQLKeywords.showTargets.map(keywordItem)
        case .database:
            return databaseCandidates(schema) + catalogCandidates(schema)
        case .tableName(materializedViewsOnly: true):
            return currentObjects(schema, materializedViewsOnly: true, missing: &missing) + databaseCandidates(schema)
        case .tableName, .explainTarget:
            var items = ctes.map { CompletionItem(kind: .table, label: $0, insertText: quoteIfNeeded($0), detail: "CTE") }
            items += currentObjects(schema, materializedViewsOnly: false, missing: &missing)
            items += databaseCandidates(schema)
            if context == .explainTarget { items += explainableStatements.map(keywordItem) }
            return items
        case .afterTableReference:
            let keywords = ["WHERE", "JOIN", "LEFT JOIN", "INNER JOIN", "RIGHT JOIN", "FULL OUTER JOIN", "CROSS JOIN",
                            "ON", "USING", "AS", "GROUP BY", "ORDER BY", "HAVING", "LIMIT", "UNION ALL", "PARTITION"]
            return keywords.map(keywordItem)
        case .expression:
            let columns = columnCandidates(of: scope, schema: schema, missing: &missing)
            let aliases = scope.compactMap(\.alias).map {
                CompletionItem(kind: .alias, label: $0, insertText: quoteIfNeeded($0), detail: "alias")
            }
            let functions = SQLFunctions.all.map {
                CompletionItem(kind: .function, label: $0.name, insertText: $0.name + "(", detail: $0.signature)
            }
            return columns + aliases + functions + SQLKeywords.clauseKeywords.map(keywordItem)
        }
    }

    static func columnCandidates(of tables: [ScopeTable], schema: SchemaSnapshot, missing: inout MissingSchema) -> [CompletionItem] {
        var items: [CompletionItem] = []
        var seen = Set<String>()
        for table in tables {
            let source = table.alias ?? table.table
            if let derived = table.derivedColumns {
                for column in derived where seen.insert("\(source).\(column)").inserted {
                    items.append(CompletionItem(kind: .column, label: column, insertText: quoteIfNeeded(column), detail: source))
                }
                continue
            }
            guard let database = table.database ?? schema.currentDatabase else { continue }
            guard let columns = schema.columns(database: database, table: table.table, catalog: table.catalog) else {
                if table.database != nil || schema.object(named: table.table, in: database, catalog: table.catalog) != nil {
                    missing.columns.append(schema.key(database: database, table: table.table, catalog: table.catalog))
                }
                continue
            }
            for column in columns where seen.insert("\(source).\(column.name)").inserted {
                items.append(CompletionItem(kind: .column, label: column.name, insertText: quoteIfNeeded(column.name),
                                            detail: "\(column.columnType) · \(table.table)"))
            }
        }
        return items
    }

    /// The current database's objects.
    static func currentObjects(_ schema: SchemaSnapshot, materializedViewsOnly: Bool, missing: inout MissingSchema) -> [CompletionItem] {
        guard let current = schema.currentDatabase else { return [] }
        return objectCandidates(database: current, catalog: schema.currentCatalog, schema: schema,
                                materializedViewsOnly: materializedViewsOnly, missing: &missing)
    }

    static func objectCandidates(database: String, catalog: String, schema: SchemaSnapshot, materializedViewsOnly: Bool = false,
                                 missing: inout MissingSchema) -> [CompletionItem] {
        guard let objects = schema.objects(in: database, catalog: catalog) else {
            missing.databases.append(schema.path(database: database, catalog: catalog))
            return []
        }
        return objects.compactMap { object in
            let kind: CompletionItem.Kind
            switch object.kind {
            case .table: kind = .table
            case .view, .systemView: kind = .view
            case .asyncMaterializedView, .syncMaterializedView: kind = .materializedView
            case .externalTable: kind = .externalTable
            }
            if materializedViewsOnly, kind != .materializedView { return nil }
            // Sync MVs cannot be queried directly by name.
            if object.kind == .syncMaterializedView, !materializedViewsOnly { return nil }
            return CompletionItem(kind: kind, label: object.name, insertText: quoteIfNeeded(object.name), detail: object.kind.displayName)
        }
    }

    static func databaseCandidates(_ schema: SchemaSnapshot) -> [CompletionItem] {
        schema.databases.map(databaseItem)
    }

    static func databaseCandidates(catalog: String, schema: SchemaSnapshot, missing: inout MissingSchema) -> [CompletionItem] {
        guard let databases = schema.databases(in: catalog) else {
            missing.catalogs.append(catalog)
            return []
        }
        return databases.map(databaseItem)
    }

    static func databaseItem(_ name: String) -> CompletionItem {
        CompletionItem(kind: .database, label: name, insertText: quoteIfNeeded(name), detail: "database")
    }

    static func catalogCandidates(_ schema: SchemaSnapshot) -> [CompletionItem] {
        schema.catalogs.map { CompletionItem(kind: .catalog, label: $0, insertText: quoteIfNeeded($0), detail: "catalog") }
    }

    static func keywordItem(_ keyword: String) -> CompletionItem {
        CompletionItem(kind: .keyword, label: keyword, insertText: keyword, detail: nil)
    }

    /// Back-quotes identifiers that are reserved words or contain unusual characters.
    public static func quoteIfNeeded(_ name: String) -> String {
        let simple = name.utf16.enumerated().allSatisfy { offset, unit in
            offset == 0 ? SQLLexer.isIdentifierStart(unit) && unit < 0x80 : SQLLexer.isIdentifierPart(unit) && unit < 0x80
        }
        if simple, !StarRocksCompletionVocabulary.reservedWords.contains(name.uppercased()) { return name }
        return SQLText.quoteIdentifier(name)
    }
}
