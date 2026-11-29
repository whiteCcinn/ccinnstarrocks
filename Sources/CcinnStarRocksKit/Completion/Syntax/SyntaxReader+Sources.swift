import Foundation

/// The tables of a FROM list, of USING in a DELETE.
struct SourceList {
    /// The clauses that may follow the list, the likeliest first.
    var followers: [String]
    var role: CompletionPosition.TableRole = .from
    /// Offered with the first table.
    var openers: [String] = []
    /// The list stands in parentheses: `(a JOIN b)`.
    var isParenthesized = false
}

/// Whether a join takes a condition, or cannot do without.
private enum JoinCriteria {
    case none, optional, required
}

/// How a source is introduced.
private enum Introduction {
    case first, comma, join(JoinCriteria)

    var isJoin: Bool {
        if case .join = self { return true }
        return false
    }
}

extension SyntaxReader {
    /// `a [AS] x, b JOIN c ON …`.
    mutating func readSources(_ block: Int, _ list: SourceList) {
        readSource(block, list, .first)
        readJoins(block, list)
    }

    var startsJoin: Bool {
        guard CompletionKeywords.joins.starts.contains(word) else { return false }
        return word != "LEFT" && word != "RIGHT" || word(after: 1) != "("
    }

    /// What follows the first source: joins with their conditions, and more sources after commas.
    mutating func readJoins(_ block: Int, _ list: SourceList) {
        while true {
            if accept(",") {
                readSource(block, list, .comma)
            } else if startsJoin {
                readJoin(block, list)
            } else if word == "ON" {
                readJoinCondition(block, list)
            } else if word == "USING" {
                readJoinColumns(list)
            } else {
                return
            }
        }
    }

    private mutating func readJoin(_ block: Int, _ list: SourceList) {
        guard let phrase = acceptPhrase(CompletionKeywords.joins) else { return }
        // `JOIN [BROADCAST] t`
        if word == "[" {
            readBrackets { (reader: inout SyntaxReader) -> Void in
                reader.offer(.keywords, CompletionKeywords.joinHints)
                while !reader.atEnd, !reader.closesBrackets, !reader.endsParentheses { reader.skipAnything() }
            }
        }
        let criteria: JoinCriteria
        switch phrase {
        case "CROSS JOIN": criteria = .none
        case "JOIN", "INNER JOIN": criteria = .optional
        default: criteria = .required
        }
        readSource(block, list, .join(criteria))
    }

    private mutating func readJoinCondition(_ block: Int, _ list: SourceList) {
        next()
        var context = ExpressionContext(clause: .on, block: block)
        context.isJoinCondition = true
        context.followers = CompletionKeywords.joinPhrases + list.followers.filter { !CompletionKeywords.joinPhrases.contains($0) }
        readExpression(context)
    }

    private mutating func readJoinColumns(_ list: SourceList) {
        next()
        offer(.nothing)
        _ = readNames { (names: [String]) -> CompletionPosition.Slot in .column(.using, listed: names) }
        offer(.keywords, list.followers)
    }

    // MARK: One source

    private mutating func readSource(_ block: Int, _ list: SourceList, _ introduction: Introduction) {
        let role: CompletionPosition.TableRole
        switch introduction {
        case .first: role = list.role
        case .comma: role = .from
        case .join: role = .join
        }
        if case .first = introduction { offer(.table(role), list.openers) } else { offer(.table(role), ["LATERAL"]) }
        let start = index
        switch word {
        case "(":
            readSourceParentheses(block, list, introduction)
        case "LATERAL":
            next()
            offer(.keywords, ["UNNEST"])
            if word == "(" {
                readDerived(block, list, introduction, nesting: .lateral, from: start)
            } else if isName {
                readTableOrFunction(block, list, introduction, role: role)
            }
        case "TABLE" where word(after: 1) == "(" || source.isLast(index):
            readTableOfFunction(block, list, introduction)
        case "FILES" where word(after: 1) == "(":
            readTableOrFunction(block, list, introduction, role: role)
        case "DUAL":
            next()
            offer(.keywords, list.followers)
        default:
            if isName { readTableOrFunction(block, list, introduction, role: role) }
        }
    }

    private mutating func readTableOrFunction(_ block: Int, _ list: SourceList, _ introduction: Introduction,
                                              role: CompletionPosition.TableRole) {
        let start = index
        let path = readPath(of: .table(role))
        guard path.isComplete else { return }
        var kind = SQLOutline.Source.Kind.table(path: path.parts)
        if word == "(", let name = path.parts.last {
            kind = .function(name: name, columns: readTableFunction(named: name, block))
        }
        append(kind, to: block, list, introduction, path: path.parts, from: start)
    }

    /// `TABLE(generate_series(1, 10))`.
    private mutating func readTableOfFunction(_ block: Int, _ list: SourceList, _ introduction: Introduction) {
        let start = index
        next()
        offer(.nothing)
        var kind = SQLOutline.Source.Kind.function(name: "TABLE", columns: [])
        readParentheses { (reader: inout SyntaxReader) -> Void in
            var context = ExpressionContext(clause: .from, block: block)
            context.startsItem = false
            guard reader.isName, reader.word(after: 1) == "(" else {
                reader.readExpression(context)
                return
            }
            let name = reader.source.name(at: reader.index)
            reader.next()
            kind = .function(name: name, columns: reader.readTableFunction(named: name, block))
        }
        append(kind, to: block, list, introduction, path: nil, from: start)
    }

    /// `( SELECT … ) d`, or `(a JOIN b ON …)`.
    private mutating func readSourceParentheses(_ block: Int, _ list: SourceList, _ introduction: Introduction) {
        if opensDerivedTable {
            readDerived(block, list, introduction, nesting: .derivedTable, from: index)
        } else {
            readSourceGroup(block, list, introduction)
        }
    }

    /// The parenthesis here holds a query, or nothing yet.
    private var opensDerivedTable: Bool {
        let opening = word(after: 1)
        return CompletionKeywords.queryWords.contains(opening) || opening == ")" || source.isLast(index) || endsSources(at: index + 1)
    }

    private mutating func readSourceGroup(_ block: Int, _ list: SourceList, _ introduction: Introduction) {
        let start = index
        let before = blocks[block].sources.count
        readParentheses { (reader: inout SyntaxReader) -> Void in reader.readGroupedSources(block, list, introduction) }
        // `((SELECT …) UNION (SELECT …)) d`: the alias of the one derived table inside.
        if blocks[block].sources.count == before + 1, let last = blocks[block].sources.last, last.alias == nil, case .derived = last.kind {
            blocks[block].sources.removeLast()
            append(last.kind, to: block, list, introduction, path: nil, from: start)
        } else {
            offer(.keywords, afterSource(list, introduction))
        }
    }

    private mutating func readGroupedSources(_ block: Int, _ list: SourceList, _ introduction: Introduction) {
        var inner = list
        inner.role = introduction.isJoin ? .join : .from
        inner.followers = []
        inner.openers = CompletionKeywords.derivedStarters
        inner.isParenthesized = true
        readSource(block, inner, introduction.isJoin ? introduction : .first)
        readJoins(block, inner)
    }

    /// A clause starts here: the parenthesis before it is unfinished.
    private func endsSources(at position: Int) -> Bool {
        let word = source.word(at: position)
        return CompletionKeywords.queryClauses.contains(word) && word != "SELECT"
    }

    private mutating func readDerived(_ block: Int, _ list: SourceList, _ introduction: Introduction, nesting: SQLOutline.Nesting,
                                      from start: Int) {
        var body: Int?
        readParentheses { (reader: inout SyntaxReader) -> Void in body = reader.readDerivedQuery(block, introduction, nesting: nesting) }
        // `((SELECT …) UNION (SELECT …)) d`
        if let body, list.isParenthesized, CompletionKeywords.setOperators.contains(word) { readSetOperations(first: body) }
        append(.derived(block: body), to: block, list, introduction, path: nil, from: start)
    }

    private mutating func readDerivedQuery(_ block: Int, _ introduction: Introduction, nesting: SQLOutline.Nesting) -> Int? {
        offer(nesting == .lateral ? .keywords : .table(introduction.isJoin ? .join : .from), CompletionKeywords.derivedStarters)
        guard word == "WITH" || startsQueryTerm else { return nil }
        let body = openBlock(.select, nesting: nesting, parent: block)
        readQuery(body)
        closeBlock(body)
        return body
    }

    // MARK: After a source

    /// Adds a source to `block` with what belongs to it after its name: partitions, tablets, a time, alias, PIVOT.
    private mutating func append(_ kind: SQLOutline.Source.Kind, to block: Int, _ list: SourceList, _ introduction: Introduction,
                                 path: [String]?, from start: Int) {
        var added = SQLOutline.Source(kind: kind, alias: nil, columnAliases: nil, range: range(from: start), isJoined: introduction.isJoin)
        let position = blocks[block].sources.count
        blocks[block].sources.append(added)
        var selections: [String] = CompletionKeywords.tableSelections.phrases.texts
        if case .table = kind {} else { selections = [] }
        while true {
            offerAfterSource(added, list, introduction, path: path, selections: selections)
            if startsSelection {
                selections = CompletionKeywords.tableSelections.after(word == "TABLET" ? "TABLET" : "PARTITION")
                readSelection()
            } else if startsTimeTravel {
                selections = CompletionKeywords.tableSelections.after("FOR VERSION AS OF")
                readTimeTravel()
            } else if word == "PIVOT", word(after: 1) == "(" || source.isLast(index) {
                next()
                offer(.nothing)
                readAnything(block)
            } else if word == "[" {
                // `t [_META_]`
                readBrackets { (reader: inout SyntaxReader) -> Void in
                    while !reader.atEnd, !reader.closesBrackets, !reader.endsParentheses { reader.skipAnything() }
                }
            } else if added.alias == nil, readAlias(of: &added, path: path) {
                added.range = range(from: start)
                blocks[block].sources[position] = added
            } else {
                break
            }
        }
    }

    private mutating func offerAfterSource(_ added: SQLOutline.Source, _ list: SourceList, _ introduction: Introduction, path: [String]?,
                                           selections: [String]) {
        guard atEnd else { return }
        var keywords = afterSource(list, introduction)
        if added.alias == nil { keywords += ["AS"] + selections }
        guard added.alias == nil, let path else {
            offer(.keywords, keywords)
            return
        }
        offer(.tableAlias(path: path), keywords)
    }

    /// The clauses after a source; a joined one takes its condition first.
    private func afterSource(_ list: SourceList, _ introduction: Introduction) -> [String] {
        switch introduction {
        case .join(.required): ["ON", "USING"]
        case .join(.optional): ["ON", "USING"] + list.followers
        case .join(.none), .first, .comma: list.followers
        }
    }

    private mutating func readAlias(of added: inout SQLOutline.Source, path: [String]?) -> Bool {
        if accept("AS") {
            offer(path.map { .tableAlias(path: $0) } ?? .nothing)
            guard source.isAliasAfterAs(at: index) else { return false }
        } else if !source.isAlias(at: index) {
            return false
        }
        added.alias = source.name(at: index)
        next()
        if word == "(" { added.columnAliases = readNames { _ in .nothing } }
        return true
    }

    /// `PARTITION (p1, p2)`, `TEMPORARY PARTITION (p)`, `TABLET (10001)`: which part of the table is read.
    private var startsSelection: Bool {
        switch word {
        case "PARTITION", "PARTITIONS", "TABLET": word(after: 1) == "(" || source.isLast(index) || (word == "PARTITION" && source.isName(at: index + 1))
        case "TEMPORARY": word(after: 1) == "PARTITION" || word(after: 1) == "PARTITIONS" || source.isLast(index)
        default: false
        }
    }

    private mutating func readSelection() {
        if accept("TEMPORARY") { offer(.keywords, ["PARTITION"]) }
        next()
        offer(.nothing)
        if word == "(" {
            skipParentheses()
        } else if isName {
            next()
        }
    }

    /// `FOR VERSION AS OF 1`, `FOR TIMESTAMP AS OF now()`, also without FOR.
    private var startsTimeTravel: Bool {
        let first = word == "FOR" ? 1 : 0
        let kind = word(after: first)
        if first == 1, source.isLast(index) { return true }
        return CompletionKeywords.timeTravels.contains(kind) && (word(after: first + 1) == "AS" || (first == 1 && source.isLast(index + 1)))
    }

    private mutating func readTimeTravel() {
        if accept("FOR") { offer(.keywords, ["VERSION AS OF", "TIMESTAMP AS OF"]) }
        next()
        offer(.keywords, ["AS OF"])
        accept("AS")
        offer(.keywords, ["OF"])
        accept("OF")
        // A literal or a call: not a whole expression, since the table's alias follows.
        offer(.operand(CompletionPosition.Operand(clause: .other, startsItem: false)), CompletionKeywords.valueStarters)
        if word != "AS" { next() }
        if word == "(" { skipParentheses() }
    }

    // MARK: Table functions

    /// The arguments of a table function, and the columns it returns as far as its name tells.
    private mutating func readTableFunction(named name: String, _ block: Int) -> [String] {
        var context = ExpressionContext(clause: .from, block: block)
        context.call = name.uppercased()
        context.startsItem = false
        readParentheses { (reader: inout SyntaxReader) -> Void in reader.readQueryOrList(context) }
        return CompletionKeywords.tableFunctionColumns[name.uppercased()] ?? []
    }
}
