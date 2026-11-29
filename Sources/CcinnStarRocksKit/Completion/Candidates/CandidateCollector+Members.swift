import Foundation
import StarRocksKit

/// Positions that take nothing but columns, and names after a dot.
extension CandidateCollector {
    // MARK: Column lists

    mutating func addColumns(_ role: CompletionPosition.ColumnRole, listed: [String]) {
        let listed = Set(listed.map { $0.lowercased() })
        switch role {
        case .insertColumn:
            addInsertColumns(except: listed)
        case .setTarget:
            addSetTargets(except: listed)
        case .using:
            addUsingColumns(except: listed)
        case .excluded:
            addExcludedColumns(except: listed)
        case let .ddl(table):
            addDefinitionColumns(of: table, except: listed)
            return
        }
        if hasColumnsOrSnippets { autoOpen = .softly }
    }

    /// The columns a CREATE TABLE defines, those its query returns, or those the table has.
    private mutating func addDefinitionColumns(of table: [String], except listed: Set<String>) {
        if let block = context.block, !block.definedColumns.isEmpty {
            addDefinedColumns(except: listed)
            return
        }
        if let query = definingQuery {
            for column in ScopeColumns(scope.outputColumns(of: query)).list where !listed.contains(column.key) { addPlain(column, of: table.last) }
            return
        }
        for column in (scope.columns(ofTable: table) ?? .none).list where !listed.contains(column.key) { addPlain(column, of: table.last) }
    }

    /// The query of `CREATE MATERIALIZED VIEW … AS`, `CREATE TABLE … AS`.
    private var definingQuery: Int? {
        context.outline.blocks.firstIndex { $0.parent == context.position.block && $0.nesting == .derivedTable && $0.verb == .select }
    }

    private mutating func addPlain(_ column: ScopeColumn, of source: String?) {
        add(CompletionItem(column: column.name, info: column.info, source: source, insertText: context.written(column.name),
                           relevance: CompletionRelevance.column))
    }

    private mutating func addInsertColumns(except listed: Set<String>) {
        guard let target = insertTarget() else { return }
        let columns = target.columns.list
        if listed.isEmpty, columns.count >= 2 {
            addList(columns.map { context.written($0.name) }, detail: "all \(columns.count) columns")
        }
        for column in columns where !listed.contains(column.key) { addPlain(column, of: target.qualifier) }
    }

    /// The table an INSERT or UPDATE writes to.
    private mutating func insertTarget() -> ScopeSource? {
        guard let source = context.block?.sources.first else { return nil }
        return scope.resolve(source, in: context.position.block)
    }

    private mutating func addSetTargets(except listed: Set<String>) {
        // Only the table being updated, the first source, is written to; its columns are named without it.
        guard let target = insertTarget() else { return }
        for column in target.columns.list where !listed.contains(column.key) { addPlain(column, of: target.qualifier) }
    }

    /// `SELECT * EXCLUDE (|`: any column of the block's sources, without a qualifier.
    private mutating func addExcludedColumns(except listed: Set<String>) {
        for source in scope.sources(of: context.position.block) {
            for column in source.columns.list where !listed.contains(column.key) { addPlain(column, of: source.qualifier) }
        }
    }

    /// The columns the joined table shares with those before it.
    private mutating func addUsingColumns(except listed: Set<String>) {
        let cursor = context.cursor
        let sides = JoinSides.ofCondition(in: context)
        let sources = scope.sources(of: context.position.block) { (source: SQLOutline.Source) -> Bool in
            sides?.contains(source, before: cursor) ?? (source.range.upperBound <= cursor)
        }
        guard let joined = sources.last else { return }
        var seen = Set<ObjectIdentifier>()
        let left = sources.dropLast().filter { !(sides?.isRight($0.outline) ?? false) }
        let earlier = left.map(\.columns).filter { seen.insert(ObjectIdentifier($0)).inserted }
        for column in joined.columns.list where !listed.contains(column.key) {
            guard earlier.contains(where: { $0.column(withKey: column.key) != nil }) else { continue }
            addPlain(column, of: joined.qualifier)
        }
    }

    // MARK: After a dot

    mutating func addMembers(of path: [String], _ member: CompletionPosition.Member) {
        switch member {
        case let .table(role): addTableMembers(of: path, role)
        case .database: addDatabaseMembers(of: path)
        case .column: addColumnMembers(of: path)
        }
    }

    /// `FROM shop.|`, `FROM lake.|`, `FROM lake.web.|`. A name of two parts is a database and a table; a catalog may have
    /// the database's name.
    private mutating func addTableMembers(of path: [String], _ role: CompletionPosition.TableRole) {
        guard let head = path.last else { return }
        switch path.count {
        case 1:
            let isCatalog = schema.isCatalog(head)
            if !isCatalog || schema.isDatabase(head) { addObjects(of: schema.path(database: head), role) }
            if isCatalog { addDatabases(ofCatalog: head, qualifying: true) }
        case 2:
            addObjects(of: schema.path(database: head, catalog: path[0]), role)
        default:
            break
        }
    }

    /// `USE lake.|`, `CREATE TABLE lake.|`.
    private mutating func addDatabaseMembers(of path: [String]) {
        guard path.count == 1, schema.isCatalog(path[0]) else { return }
        addDatabases(ofCatalog: path[0], qualifying: context.position.isNewName)
    }

    private mutating func addDatabases(ofCatalog catalog: String, qualifying: Bool) {
        guard let databases = schema.databases(in: catalog) else {
            scope.needsCatalog(catalog)
            return
        }
        add(databases: databases, qualifying: qualifying)
    }

    private mutating func addObjects(of database: DatabasePath, _ role: CompletionPosition.TableRole) {
        guard let index = schema.indexes[database] else {
            scope.needsDatabase(database)
            return
        }
        let writer = tableWriter(role)
        for segment in index.relations(for: role) {
            add(segment, relevance: CompletionRelevance.table, finish: { (item: CompletionItem, _: String) -> CompletionItem in writer.written(item) })
        }
    }

    /// The columns of what `path` names, or what it qualifies. An alias hides everything else of that name, a table of the
    /// statement hides a catalog.
    private mutating func addColumnMembers(of path: [String]) {
        guard let head = path.last else { return }
        let source = scope.visibleOutlineSources(of: context.position.block).first { CompletionScope.names($0.source, path) }
        if let source {
            addMembers(of: scope.resolve(source.source, in: source.block, level: source.level))
            if source.source.alias != nil { return }
        }
        if path.count == 1, schema.isDatabase(head) {
            addObjects(of: schema.path(database: head), .target)
            return
        }
        guard source == nil else { return }
        if path.count <= 2, schema.isCatalog(path[0]), !namesTable(path) {
            if path.count == 1 { addDatabases(ofCatalog: head, qualifying: true) } else { addObjects(of: schema.path(database: head, catalog: path[0]), .target) }
            return
        }
        // A table the statement does not read (yet).
        for column in (scope.columns(ofTable: path) ?? .none).list { addPlain(column, of: head) }
    }

    /// `path` is a table of the current database, or of the current catalog.
    private func namesTable(_ path: [String]) -> Bool {
        guard let table = path.last, let database = path.count >= 2 ? path[path.count - 2] : schema.currentDatabase else { return false }
        return schema.index(of: database)?.relation(named: table) != nil
    }

    private mutating func addMembers(of source: ScopeSource) {
        let comparison = comparison(with: source)
        for column in source.columns.list {
            let relevance = comparison?.relevance(of: column, ofSource: Self.memberSource) ?? CompletionRelevance.column
            add(CompletionItem(column: column.name, info: column.info, source: source.qualifier,
                               insertText: context.written(column.name), relevance: relevance))
        }
    }

    // MARK: The other side of a comparison

    /// Places of the two sources of `c.id = o.|`.
    private static let memberSource = 0
    private static let otherSource = 1

    /// `c.id = o.|`: the column on the other side, so the one that fits it comes first. Only a qualified one: which
    /// source a plain name belongs to depends on them all.
    private mutating func comparison(with source: ScopeSource) -> ColumnComparison? {
        guard let path = comparedPath(), path.count >= 2, let name = path.last else { return nil }
        let qualifier = Array(path.dropLast())
        guard let other = scope.visibleOutlineSources(of: context.position.block).first(where: { CompletionScope.names($0.source, qualifier) }),
              let column = scope.resolve(other.source, in: other.block, level: other.level).columns.column(named: name) else { return nil }
        let place = other.source == source.outline ? Self.memberSource : Self.otherSource
        return ColumnComparison(source: place, column: column, schema: schema)
    }

    private static let comparisons: Set<String> = ["=", "<=>", "<>", "!=", "<", ">", "<=", ">="]

    /// The name before the comparison that the dotted name at the cursor ends.
    private func comparedPath() -> [String]? {
        var index = context.tokenIndex(at: context.cursor) - 1
        guard let own = path(endingAt: &index, afterDot: true), !own.isEmpty, context.tokens.indices.contains(index) else { return nil }
        let token = context.tokens[index]
        guard token.kind == .operator, Self.comparisons.contains(context.lexer.text(of: token)) else { return nil }
        index -= 1
        return path(endingAt: &index, afterDot: false)
    }

    /// Reads `a.b` backwards from `index`, leaving it before the name; `a.b.` with `afterDot`.
    private func path(endingAt index: inout Int, afterDot: Bool) -> [String]? {
        var parts: [String] = []
        var expectsDot = afterDot
        while context.tokens.indices.contains(index), parts.count < 4 {
            let token = context.tokens[index]
            if expectsDot {
                guard context.isPunctuation(token, 0x2E) else { break }
            } else {
                guard CompletionEngine.isName(token) else { return nil }
                parts.insert(context.lexer.identifierValue(of: token), at: 0)
            }
            expectsDot.toggle()
            index -= 1
        }
        return parts.isEmpty ? nil : parts
    }
}
