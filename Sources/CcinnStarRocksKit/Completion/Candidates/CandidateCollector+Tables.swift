import Foundation
import StarRocksKit

/// Tables, databases and catalogs.
extension CandidateCollector {
    // MARK: Tables

    mutating func addTables(_ role: CompletionPosition.TableRole) {
        // `FROM (|`: more often a query than a table, so the list waits for a letter.
        autoOpen = opensQuery ? .whenTyping : .immediately
        let writer = tableWriter(role)
        let finish: CompletionPart.Finish = { (item: CompletionItem, _: String) -> CompletionItem in writer.written(item) }
        if role == .from || role == .join { addCommonTables(writer) }
        var boosts = TableBoosts()
        switch role {
        case .from: boosts = boostsForSelectedColumns()
        case .join: boosts = addJoins()
        case .target, .view, .materializedView: break
        }
        if let index = schema.currentIndex {
            for segment in index.relations(for: role) {
                add(segment, relevance: CompletionRelevance.table, boosts: boosts.positions(in: segment), finish: finish)
            }
        } else if let current = schema.currentDatabase {
            scope.needsDatabase(schema.path(database: current))
        }
        addDatabases(qualifying: true)
        addCatalogs(qualifying: true)
        addQualifiedTables(role, relevance: CompletionRelevance.qualifiedTable, writer)
        // Once a few letters say so: they are rarer than tables.
        if role == .from || role == .join { add(FunctionItems.tables, relevance: CompletionRelevance.function, minimumPrefix: 2, finish: functionFinish) }
    }

    private var opensQuery: Bool { context.position.keywords.first == "SELECT" && context.position.slot != .explainTarget }

    private mutating func addCommonTables(_ writer: TableWriter) {
        for table in scope.visibleCommonTables(in: context.position.block) {
            let item = CompletionItem(kind: .table, label: table.name, insertText: context.written(table.name), detail: "CTE",
                                      relevance: CompletionRelevance.commonTable)
            add(writer.written(item))
        }
    }

    /// The tables of the other loaded databases, with their databases and, outside the current catalog, catalogs.
    mutating func addQualifiedTables(_ role: CompletionPosition.TableRole, relevance: Int, _ writer: TableWriter, isExtra: Bool = false) {
        let current = schema.currentDatabase.map { schema.path(database: $0) }
        let minimumPrefix = context.isWidened || current == nil ? 0 : 3
        let currentCatalog = schema.currentCatalog.lowercased()
        func order(_ path: DatabasePath) -> (Int, String) { (path.catalog == currentCatalog ? 0 : 1, path.description) }
        for (path, index) in schema.indexes.sorted(by: { order($0.key) < order($1.key) }) where path != current {
            let isSystem = ServerDatabase(catalog: index.catalog, name: index.database).isSystem
            let qualifier: [String] = path.catalog == currentCatalog ? [index.database] : [index.catalog, index.database]
            for segment in index.relations(for: role) {
                var part = CompletionPart(segment, relevance: isSystem ? relevance - 1 : relevance)
                part.minimumPrefix = minimumPrefix
                part.bestMatch = .laterWord
                part.isExtra = isExtra
                part.labelPrefix = qualifier.joined(separator: ".") + "."
                part.finish = { (item: CompletionItem, _: String) -> CompletionItem in writer.written(item, in: qualifier) }
                parts.append(part)
            }
        }
    }

    // MARK: Aliases

    /// How a listed table goes in: quoted, qualified, with an alias if tables get one here.
    struct TableWriter: Sendable {
        let context: CompletionContext
        /// The names an alias must not repeat; `nil` where tables get none.
        let taken: Set<String>?

        func written(_ item: CompletionItem, in qualifier: [String] = []) -> CompletionItem {
            guard !qualifier.isEmpty || taken != nil || context.isQuoted else { return item }
            let path = qualifier + [item.label]
            var text = context.qualified(path)
            if let taken { text += " " + TableAliases.alias(for: item.label, taken: taken) }
            return item.with(label: path.joined(separator: "."), insertText: text)
        }
    }

    func tableWriter(_ role: CompletionPosition.TableRole) -> TableWriter {
        let addsAliases = context.options.addsTableAliases && (role == .from || role == .join) && acceptsAlias
        return TableWriter(context: context, taken: addsAliases ? takenNames : nil)
    }

    /// The grammar takes an alias right after the name, and there is none yet.
    private var acceptsAlias: Bool {
        if sourceAtCursor?.alias != nil { return false }
        guard let next = context.nextToken else { return true }
        switch next.kind {
        case .quotedIdentifier, .string:
            return false
        case .keyword, .identifier:
            // A word that may be a name is taken for an alias.
            let word = context.lexer.text(of: next).uppercased()
            return CompletionKeywords.endsAlias.contains(word) && !Self.notAfterAlias.contains(word)
        case .punctuation:
            return !context.isPunctuation(next, 0x2E) && !context.isPunctuation(next, 0x28)
        case .number, .comment, .operator, .variable:
            return true
        }
    }

    /// The alias or condition that is there already, and what stands between a table and its alias.
    private static let notAfterAlias: Set<String> = ["AS", "ON", "USING", "FOR", "PARTITION", "TEMPORARY", "TABLET"]

    /// The source whose name is being completed.
    private var sourceAtCursor: SQLOutline.Source? {
        context.block?.sources.first { $0.range.lowerBound <= context.cursor && context.cursor < $0.range.upperBound }
    }

    /// The names a new source must not repeat, lower-cased.
    private var takenNames: Set<String> {
        var names = Set<String>()
        let atCursor = sourceAtCursor
        for visible in scope.visibleOutlineSources(of: context.position.block) where visible.source != atCursor {
            if let qualifier = visible.source.qualifier { names.insert(qualifier.lowercased()) }
        }
        for table in scope.visibleCommonTables(in: context.position.block) { names.insert(table.name.lowercased()) }
        return names
    }

    /// `FROM orders |`: the alias people write, so the letters typed for it are not taken for a keyword.
    mutating func addAlias(for path: [String]) {
        guard let table = path.last else { return }
        let alias = TableAliases.alias(for: table, taken: takenNames)
        add(CompletionItem(kind: .alias, label: alias, insertText: context.written(alias), detail: "alias of \(table)",
                           relevance: CompletionRelevance.unlikely))
    }

    // MARK: What fits the statement

    /// Relevance added to tables of the current database, by lower-cased name.
    struct TableBoosts {
        private(set) var byName: [String: Int] = [:]

        mutating func raise(_ table: String, to relevance: Int) {
            let name = table.lowercased()
            byName[name] = max(byName[name] ?? 0, relevance - CompletionRelevance.table)
        }

        func positions(in segment: CompletionSegment) -> [Int: Int] {
            var result: [Int: Int] = [:]
            for (name, boost) in byName {
                if let index = segment.index(ofLowercased: name) { result[index] = boost }
            }
            return result
        }
    }

    /// So many columns of the SELECT list tell which table it means.
    private static let maxSelectedColumns = 8

    /// `SELECT city, total FROM |`: the tables that have those columns first.
    private func boostsForSelectedColumns() -> TableBoosts {
        var boosts = TableBoosts()
        var names = Set<String>()
        for output in context.block?.outputs ?? [] {
            if case let .column(path) = output.value, let name = path.last, names.count < Self.maxSelectedColumns { names.insert(name.lowercased()) }
        }
        guard !names.isEmpty, let index = schema.currentIndex else { return boosts }
        for entry in index.columnDirectory(schema.columnsByTable).entries {
            let held = names.reduce(0) { $0 + (entry.columns.contains(lowercased: $1) ? 1 : 0) }
            if held > 0 { boosts.raise(entry.table, to: CompletionRelevance.table + 100 * held / names.count) }
        }
        return boosts
    }

    // MARK: Joins

    private static let maxJoins = 60
    /// Words between the kind of a join and its table.
    private static let joinWords: Set<String> = ["JOIN", "INNER", "LEFT", "RIGHT", "OUTER", "FULL", "SEMI", "ANTI", "ASOF"]

    /// The joins the schema suggests with the sources so far; the tables that take part, to list them first.
    private mutating func addJoins() -> TableBoosts {
        var boosts = TableBoosts()
        let finder = JoinConditions(schema: schema)
        let accepts = acceptsAlias && takesCondition
        let taken = takenNames
        let atCursor = sourceAtCursor
        let before = (context.block?.sources ?? []).filter { $0 != atCursor && $0.range.upperBound <= context.cursor }
        let sides = JoinSides.ofNextJoin(in: context)
        let sources = before.filter { sides?.contains($0, before: context.cursor) ?? true }
        let usesAliases = context.options.addsTableAliases || before.contains { $0.alias != nil }
        let present = Set(before.compactMap { scope.baseTable(of: $0, in: context.position.block) })
        // The nearest source first: joins usually continue from it.
        for source in sources.reversed().prefix(JoinConditions.maxSources) {
            guard let resolved = resolveForJoin(source), let qualifier = resolved.qualifier else { continue }
            for partner in finder.partners(of: resolved) where own.count < Self.maxJoins {
                let isTrusted = partner.condition.confidence >= JoinCondition.trusted
                if isInCurrentDatabase(partner.table) {
                    boosts.raise(partner.table.table, to: isTrusted ? CompletionRelevance.trustedTable : CompletionRelevance.inferredTable)
                }
                guard accepts else { continue }
                let isRepeated = present.contains(partner.table) && partner.table != resolved.table
                add(join: partner, to: qualifier, isRepeated: isRepeated, usesAliases: usesAliases, taken: taken)
            }
        }
        return boosts
    }

    /// CROSS joins have no condition.
    private var takesCondition: Bool {
        var index = context.tokenIndex(at: context.cursor) - 1
        while context.tokens.indices.contains(index), let word = context.word(of: context.tokens[index]) {
            if word == "CROSS" { return false }
            guard Self.joinWords.contains(word) else { break }
            index -= 1
        }
        return true
    }

    /// Relationships need no columns; without any, names do.
    private mutating func resolveForJoin(_ source: SQLOutline.Source) -> ScopeSource? {
        guard let table = scope.baseTable(of: source, in: context.position.block) else { return nil }
        if schema.relationshipsByTable[table]?.isEmpty == false, schema.columnsByTable[table] == nil {
            return ScopeSource(outline: source, level: 0, table: table, columns: .none, isKnown: false)
        }
        return scope.resolve(source, in: context.position.block)
    }

    private func isInCurrentDatabase(_ table: TableKey) -> Bool {
        schema.currentDatabase.map { schema.path(database: $0) } == table.databasePath
    }

    private mutating func add(join partner: JoinPartner, to source: String, isRepeated: Bool, usesAliases: Bool, taken: Set<String>) {
        let index = schema.indexes[partner.table.databasePath]
        let table = index?.relation(named: partner.table.table)?.name ?? partner.table.table
        let qualifier = qualifier(of: partner.table, index)
        let alias = usesAliases || taken.contains(table.lowercased()) ? TableAliases.alias(for: table, taken: taken) : nil
        let names: (String) -> String = { $0 }
        func text(_ written: (String) -> String) -> String {
            let name = (qualifier + [table]).map(written).joined(separator: ".")
            let joined = alias ?? written(table)
            let pairs = partner.condition.pairs.map { (pair: JoinCondition.Pair) -> String in
                "\(joined).\(written(pair.joined)) = \(written(source)).\(written(pair.source))"
            }
            let on = letterCase.keyword("ON")
            let condition = pairs.joined(separator: " \(letterCase.keyword("AND")) ")
            return [name, alias, on, condition].compactMap { $0 }.joined(separator: " ")
        }
        let confidence = partner.condition.confidence
        let isTrusted = confidence >= JoinCondition.trusted
        let relevance = isTrusted ? (isRepeated ? CompletionRelevance.repeatedJoin : CompletionRelevance.trustedJoin) + confidence - JoinCondition.trusted
            : CompletionRelevance.inferredJoin + confidence / 2
        let start = qualifier.reduce(0) { $0 + $1.utf16.count + 1 }
        add(CompletionItem(kind: .snippet, label: text(names), insertText: text(CompletionEngine.quoteIfNeeded),
                           detail: confidence >= 100 ? "foreign key" : "relationship", relevance: relevance),
            matching: start..<(start + table.utf16.count))
    }

    /// What stands before the name of a table that is not in the current database.
    private func qualifier(of table: TableKey, _ index: SchemaIndex?) -> [String] {
        if isInCurrentDatabase(table) { return [] }
        let database = index?.database ?? table.database
        return table.catalog == schema.currentCatalog.lowercased() ? [database] : [index?.catalog ?? table.catalog, database]
    }

    // MARK: Databases and catalogs

    /// `qualifying`: a table follows, so the database goes in with its dot and the list of its tables shows.
    mutating func addDatabases(qualifying: Bool) {
        add(databases: schema.databases, qualifying: qualifying)
    }

    mutating func add(databases: [String], qualifying: Bool) {
        add(names: databases, .database, qualifying: qualifying, relevance: CompletionRelevance.database)
    }

    /// `qualifying`: a database follows, so the catalog goes in with its dot.
    mutating func addCatalogs(qualifying: Bool) {
        add(names: schema.catalogs, .catalog, qualifying: qualifying, relevance: CompletionRelevance.catalog)
    }

    private mutating func add(names: [String], _ kind: CompletionItem.Kind, qualifying: Bool, relevance: Int) {
        // Its dot may be there already.
        let qualifying = qualifying && !context.isFollowedByDot
        let items = names.map { (name: String) -> CompletionItem in
            let text = context.written(name)
            return CompletionItem(kind: kind, label: name, insertText: qualifying ? text + "." : text,
                                  detail: kind == .catalog ? "catalog" : "database", continues: qualifying)
        }
        // Written above as this position needs them.
        add(CompletionSegment(named: items), relevance: relevance, finish: { (item: CompletionItem, _: String) -> CompletionItem in item })
    }
}
