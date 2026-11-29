import Foundation
import StarRocksKit

/// What can stand at one position, and the schema that was missing to know it.
struct CollectedCandidates: Sendable {
    var parts: [CompletionPart]
    var missingColumns: [TableKey]
    var missingDatabases: [DatabasePath]
    var missingCatalogs: [String]
    var autoOpen: CompletionAutoOpen
}

/// Collects the candidates of one position: what its slot allows, resolved against the names in scope.
struct CandidateCollector {
    let context: CompletionContext
    let letterCase: CompletionLetterCase
    var scope: CompletionScope
    /// Candidates made for this position, in the order they are listed while nothing is typed.
    var own: [CompletionCandidate] = []
    var keywords: [CompletionItem] = []
    /// Keywords the grammar does not allow here, offered because everything was asked for.
    var extraKeywords: [CompletionItem] = []
    /// Prepared candidates.
    var parts: [CompletionPart] = []
    var autoOpen = CompletionAutoOpen.whenTyping

    private init(_ context: CompletionContext) {
        self.context = context
        letterCase = CompletionLetterCase(of: context)
        scope = CompletionScope(outline: context.outline, schema: context.schema)
    }

    static func collect(_ context: CompletionContext) -> CollectedCandidates {
        var collector = CandidateCollector(context)
        collector.collect()
        return CollectedCandidates(parts: collector.allParts, missingColumns: collector.scope.missingColumns,
                                   missingDatabases: collector.scope.missingDatabases, missingCatalogs: collector.scope.missingCatalogs,
                                   autoOpen: collector.autoOpen)
    }

    var schema: SchemaSnapshot { context.schema }

    private mutating func collect() {
        switch context.position.slot {
        case .nothing:
            return
        case .keywords, .statementStart, .intervalUnit, .dataType:
            break
        case .explainTarget:
            addTables(.target)
        case let .table(role):
            addTables(role)
        case .database:
            addDatabases(qualifying: context.position.isNewName)
            addCatalogs(qualifying: true)
            autoOpen = context.position.isNewName ? .whenTyping : .immediately
        case .catalog:
            addCatalogs(qualifying: context.position.isNewName)
            autoOpen = context.position.isNewName ? .whenTyping : .immediately
        case let .tableAlias(path):
            addAlias(for: path)
        case let .operand(operand):
            addOperand(operand, isJoinCondition: false)
        case let .joinCondition(operand):
            addOperand(operand, isJoinCondition: true)
        case let .column(role, listed):
            addColumns(role, listed: listed)
        case let .member(path, member):
            addMembers(of: path, member)
            return
        case let .property(properties):
            addProperties(properties)
        }
        addKeywords()
    }

    private var allParts: [CompletionPart] {
        let extra = keywordPart(extraKeywords, isExtra: true)
        return [CompletionPart(CompletionSegment(own))] + parts + [keywordPart(keywords, isExtra: false), extra]
    }

    private func keywordPart(_ items: [CompletionItem], isExtra: Bool) -> CompletionPart {
        var part = CompletionPart(CompletionSegment(items.map { CompletionCandidate($0) }))
        part.isExtra = isExtra
        part.finish = { [letterCase] (item: CompletionItem, typed: String) -> CompletionItem in
            item.with(label: letterCase.keyword(item.label, typed: typed), insertText: letterCase.keyword(item.insertText, typed: typed))
        }
        return part
    }

    // MARK: Building blocks

    mutating func add(_ item: CompletionItem, matching part: Range<Int>? = nil) {
        // `` `` `` names nothing.
        guard !item.label.isEmpty else { return }
        own.append(CompletionCandidate(item, matchedPart: part))
    }

    /// `segment` as this position offers it.
    mutating func add(_ segment: CompletionSegment, relevance: Int, boosts: [Int: Int] = [:], minimumPrefix: Int = 0,
                      isExtra: Bool = false, finish: CompletionPart.Finish? = nil) {
        var part = CompletionPart(segment, relevance: relevance)
        part.boosts = boosts
        part.minimumPrefix = minimumPrefix
        part.isExtra = isExtra
        part.finish = finish ?? quoting
        parts.append(part)
    }

    /// Prepared names are quoted where they must be; a back-quoted name takes every one quoted.
    var quoting: CompletionPart.Finish? {
        guard context.isQuoted else { return nil }
        return { (item: CompletionItem, _: String) -> CompletionItem in
            item.kind.isName ? item.with(insertText: SQLText.quoteIdentifier(item.label)) : item
        }
    }

    var hasColumnsOrSnippets: Bool { own.contains { $0.item.kind == .column || $0.item.kind == .snippet } }

    // MARK: Keywords and fixed lists

    private mutating func addKeywords() {
        let isOperand: Bool
        switch context.position.slot {
        case .operand, .joinCondition: isOperand = true
        default: isOperand = false
        }
        let isUnit = context.position.slot == .intervalUnit
        for (index, phrase) in context.position.keywords.enumerated() {
            let relevance = CompletionRelevance.keyword + max(0, 99 - index)
            if isUnit || context.position.slot == .dataType {
                let kind: CompletionItem.Kind = isUnit ? .keyword : .dataType
                keywords.append(CompletionItem(kind: kind, label: phrase, insertText: phrase, detail: nil, relevance: relevance))
            } else {
                let isLikely = index == 0 && phrase == "SELECT" && startsQuery
                keywords.append(KeywordItems.item(phrase, relevance: isLikely ? CompletionRelevance.likelyKeyword : relevance, isOperand: isOperand,
                                                  startsStatement: context.position.slot == .statementStart))
            }
        }
        guard context.isWidened else { return }
        let offered = Set(context.position.keywords)
        for word in SQLKeywords.all.subtracting(offered).sorted() {
            extraKeywords.append(KeywordItems.item(word, relevance: CompletionRelevance.widened, isOperand: isOperand))
        }
    }

    /// `a IN (|`, `FROM (|`: a query is likelier than a column or a table.
    private var startsQuery: Bool {
        switch context.position.slot {
        case let .operand(operand), let .joinCondition(operand): operand.comparedWith != nil
        case .table: true
        default: false
        }
    }

    /// `PROPERTIES (|`: the keys, quoted, with their value's quotes unless `=` follows.
    private mutating func addProperties(_ properties: CompletionPosition.Properties) {
        let keys: [String]
        switch properties {
        case .table: keys = CompletionKeywords.tableProperties
        case .materializedView: keys = CompletionKeywords.materializedViewProperties
        }
        let hasValue: Bool = context.nextToken.map { $0.kind == .operator && context.lexer.text(of: $0) == "=" } ?? false
        for (index, key) in keys.enumerated() {
            let name = "\"\(key)\""
            let text: String = hasValue ? name : name + " = \"\""
            add(CompletionItem(kind: .value, label: key, insertText: text, detail: "property", relevance: CompletionRelevance.column - index,
                               caretOffset: hasValue ? nil : text.utf16.count - 1))
        }
        autoOpen = .softly
    }
}
