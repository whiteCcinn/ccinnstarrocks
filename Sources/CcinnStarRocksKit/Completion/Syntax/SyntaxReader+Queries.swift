import Foundation

/// Queries: WITH, SELECT and its clauses, VALUES, set operations.
extension SyntaxReader {
    /// `[WITH …] query {UNION query} [ORDER BY …]`, in `block`, which the caller created.
    mutating func readQuery(_ block: Int) {
        if word == "WITH" { readWith(block) }
        guard startsQueryTerm else {
            offer(.keywords, CompletionKeywords.queryStarters.filter { $0 != "WITH" })
            return
        }
        blocks[block].verb = .select
        readQueryTerm(block, resultOf: nil)
        readSetOperations(first: block)
    }

    var startsQueryTerm: Bool {
        switch word {
        case "SELECT", "VALUES": true
        case "(": opensQuery(at: index) || opensNothing
        default: false
        }
    }

    /// Nothing but parentheses opens up to the end.
    private var opensNothing: Bool {
        var position = index
        while position < source.count {
            guard source.word(at: position) == "(", position - index < Self.maxDepth else { return false }
            position += 1
        }
        return true
    }

    /// The parentheses that open at `position` hold a query, however many more open before it.
    func opensQuery(at position: Int) -> Bool {
        var position = position
        let limit = position + Self.maxDepth
        while source.word(at: position) == "(", position < limit { position += 1 }
        return CompletionKeywords.queryWords.contains(source.word(at: position))
    }

    /// One operand of set operations. `result` is the first branch when the clauses after an operand without
    /// parentheses apply to the result of them all.
    private mutating func readQueryTerm(_ block: Int, resultOf result: Int?) {
        switch word {
        case "SELECT":
            readSelect(block, resultOf: result)
        case "VALUES":
            readRows(block)
            readClauses(block, resultOf: result)
        default:
            readParentheses { (reader: inout SyntaxReader) -> Void in
                reader.readQuery(block)
                reader.closeBlock(block)
            }
            offer(.keywords, CompletionKeywords.afterQuery)
        }
    }

    /// `UNION [ALL] query …` after the query whose first block is `first`, and the clauses that apply to the result.
    mutating func readSetOperations(first: Int) {
        var last = first
        while CompletionKeywords.setOperators.contains(word) {
            closeBlock(last)
            next()
            offer(.keywords, CompletionKeywords.afterSetOperator)
            if accept("ALL") || accept("DISTINCT") { offer(.keywords, ["SELECT"]) }
            guard startsQueryTerm else { return }
            last = openBlock(.select, nesting: .setOperationBranch(first: first), parent: blocks[first].parent)
            readQueryTerm(last, resultOf: first)
        }
        // The caller closes the first branch, nobody else the last one.
        if last != first { closeBlock(last) }
        // After parenthesised queries only the clauses of the whole are left.
        readClauses(first, resultOf: first)
    }

    // MARK: WITH

    mutating func readWith(_ block: Int) {
        next()
        offer(.keywords, ["RECURSIVE"])
        let isRecursive = accept("RECURSIVE")
        repeat {
            offer(.nothing)
            // `WITH | AS (…)`: the name is still to be written.
            guard isName || word == "AS" else { return }
            readCommonTable(block, isRecursive: isRecursive)
        } while accept(",")
    }

    private mutating func readCommonTable(_ block: Int, isRecursive: Bool) {
        let start = index
        let name = acceptName()
        offer(.keywords, ["AS"])
        let columns: [String]? = word == "(" && !opensQuery(at: index) ? readNames { _ in .nothing } : nil
        offer(.keywords, ["AS"])
        var table = SQLOutline.CommonTable(name: name ?? "", columns: columns, body: nil, range: range(from: start), isRecursive: isRecursive)
        if accept("AS") || word == "(" {
            offer(.nothing)
            readParentheses { (reader: inout SyntaxReader) -> Void in
                reader.offer(.keywords, CompletionKeywords.queryStarters)
                guard reader.word == "WITH" || reader.startsQueryTerm else { return }
                let body = reader.openBlock(.select, nesting: .commonTable, parent: block)
                reader.readQuery(body)
                reader.closeBlock(body)
                table.body = body
            }
        }
        table.range = range(from: start)
        if name != nil { blocks[block].commonTables.append(table) }
    }

    // MARK: SELECT

    private mutating func readSelect(_ block: Int, resultOf result: Int?) {
        next()
        // The aggregates of a subquery are not those of the query around it.
        let outerAggregates = aggregates
        readOutputs(block)
        readClauses(block, resultOf: result)
        aggregates = outerAggregates
    }

    private mutating func readOutputs(_ block: Int) {
        var context = ExpressionContext(clause: .select, block: block)
        context.openers = CompletionKeywords.selectModifiers
        context.followers = CompletionKeywords.afterOutput
        while CompletionKeywords.selectModifierWords.contains(word) {
            next()
            context.openers = []
        }
        // Between items the comma may be missing: `SELECT a | b, c`.
        repeat {
            readOutput(block, context)
            context.openers = []
        } while accept(",") || startsOutput
    }

    private var startsOutput: Bool {
        switch source.kind(at: index) {
        case .string, .number, .variable: true
        default: isName || word == "CASE" || word == "("
        }
    }

    /// One item of a SELECT or RETURNING list, with its alias.
    mutating func readOutput(_ block: Int, _ context: ExpressionContext) {
        let start = index
        let summary = readExpression(context)
        let value: SQLOutline.Output.Value
        if let star = summary.star {
            value = .star(qualifier: star)
            if readExcludedColumns() { offer(.keywords, context.followers.filter { $0 != "AS" }) }
        } else if let path = summary.path {
            value = .column(path: path)
        } else if summary.isEmpty {
            return
        } else {
            value = .expression(hasAggregate: summary.hasAggregate)
        }
        var alias: String?
        if accept("AS") {
            offer(.nothing)
            if source.isString(at: index) || source.isAliasAfterAs(at: index) {
                alias = source.name(at: index)
                next()
            }
        } else if summary.star == nil, source.isString(at: index) || source.isAlias(at: index) {
            alias = source.name(at: index)
            next()
        }
        blocks[block].outputs.append(SQLOutline.Output(value: value, alias: alias, range: range(from: start)))
        if alias != nil { offer(.keywords, context.followers.filter { $0 != "AS" }) }
    }

    /// `* EXCLUDE (a, b)`; whether it stands here.
    private mutating func readExcludedColumns() -> Bool {
        guard word == "EXCLUDE" || word == "EXCEPT", word(after: 1) == "(" || (word == "EXCLUDE" && source.isLast(index)) else { return false }
        next()
        offer(.nothing)
        _ = readNames { (names: [String]) -> CompletionPosition.Slot in .column(.excluded, listed: names) }
        return true
    }

    // MARK: VALUES

    /// `VALUES (…), …`, as a query: its columns are `column_0`, `column_1`, ….
    private mutating func readRows(_ block: Int) {
        next()
        offer(.nothing)
        var isFirst = true
        repeat {
            let start = index
            readParentheses { (reader: inout SyntaxReader) -> Void in
                var context = ExpressionContext(clause: .values, block: block)
                context.startsItem = false
                var position = 0
                repeat {
                    reader.readExpression(context)
                    if isFirst {
                        let output = SQLOutline.Output(value: .expression(hasAggregate: false), alias: "column_\(position)",
                                                       range: reader.range(from: start))
                        reader.blocks[block].outputs.append(output)
                    }
                    position += 1
                } while reader.accept(",")
            }
            isFirst = false
        } while accept(",")
        offer(.nothing)
    }

    /// `[[catalog.]db.]table` as a source of `block`; its path.
    @discardableResult
    mutating func readTable(_ block: Int, role: CompletionPosition.TableRole, keywords: [String] = []) -> [String]? {
        offer(.table(role), keywords)
        guard isName else { return nil }
        let start = index
        let path = readPath(of: .table(role))
        blocks[block].sources.append(SQLOutline.Source(kind: .table(path: path.parts), alias: nil, columnAliases: nil,
                                                       range: range(from: start), isJoined: false))
        return path.parts
    }

    // MARK: Clauses

    /// Reads the clauses of a query up to its end: `)`, a set operator, the next statement. `result` as in `readQueryTerm`.
    mutating func readClauses(_ block: Int, resultOf result: Int?) {
        while !atEnd {
            switch CompletionKeywords.clauses[word] {
            case .from: readFrom(block)
            case .where: readCondition(.where, block, followers: CompletionKeywords.afterWhere)
            case .having: readCondition(.having, block, followers: CompletionKeywords.afterHaving)
            case .groupBy: readGroupBy(block)
            case .orderBy: readOrderBy(result ?? block, sortsResult: result != nil)
            case .qualify: readCondition(.qualify, block, followers: CompletionKeywords.afterQualify)
            case .limit: readLimitClause(block)
            case .into: readInto(block)
            case nil: if !readUnknownClause(block) { return }
            }
        }
    }

    private mutating func readFrom(_ block: Int) {
        next()
        readSources(block, SourceList(followers: CompletionKeywords.afterSource))
    }

    private mutating func readLimitClause(_ block: Int) {
        guard accept("OFFSET") else {
            readLimit(followers: CompletionKeywords.afterLimit)
            return
        }
        offer(.nothing)
        next()
        offer(.keywords, CompletionKeywords.afterOffset)
    }

    /// A join whose FROM has been left for something unknown, or the unknown, which is skipped; `false` at the query's end.
    private mutating func readUnknownClause(_ block: Int) -> Bool {
        if word == ")" {
            guard depth == 0 else { return false }
            next()
            return true
        }
        if CompletionKeywords.setOperators.contains(word) || startsStatement || endsQuery { return false }
        let keywords = CompletionKeywords.afterSource
        if startsJoin || (word == "," && !blocks[block].sources.isEmpty) {
            readJoins(block, SourceList(followers: keywords))
        } else {
            readUnknown(block, followers: keywords)
        }
        return true
    }

    /// A word that starts another statement, or a clause of the statement around the query.
    private var endsQuery: Bool {
        switch word {
        case ";", "SET": true
        default: false
        }
    }

    /// A statement starts here, its `;` missing before it.
    var startsStatement: Bool {
        if CompletionKeywords.reservedStatementStarts.contains(word) { return true }
        return word == "WITH" && (word(after: 1) == "RECURSIVE" || (source.isName(at: index + 1) && ["AS", "("].contains(word(after: 2))))
    }

    mutating func readCondition(_ clause: CompletionPosition.Clause, _ block: Int, followers keywords: [String]) {
        next()
        var context = ExpressionContext(clause: clause, block: block)
        context.followers = keywords
        readExpression(context)
    }

    private mutating func readGroupBy(_ block: Int) {
        next()
        readBy()
        var context = ExpressionContext(clause: .groupBy, block: block)
        context.openers = CompletionKeywords.groupings.texts
        context.followers = CompletionKeywords.afterGroupBy
        guard CompletionKeywords.groupings.starts.contains(word), readGroupings(context) else {
            readExpressionList(context)
            return
        }
        offer(.keywords, CompletionKeywords.afterGroupBy)
    }

    /// `ROLLUP (a, b)`, `CUBE (…)`, `GROUPING SETS ((a, b), (c))`; `false` for a column of such a name.
    private mutating func readGroupings(_ context: ExpressionContext) -> Bool {
        guard word(after: 1) == "(" || word(after: 1) == "SETS" || source.isLast(index) else { return false }
        guard let grouping = acceptPhrase(CompletionKeywords.groupings) else { return true }
        offer(.nothing)
        var inner = context
        inner.openers = []
        inner.followers = []
        readParentheses { (reader: inout SyntaxReader) -> Void in
            guard grouping == "GROUPING SETS" else {
                reader.readExpressionList(inner)
                return
            }
            repeat {
                reader.offer(.nothing)
                reader.readParentheses { (reader: inout SyntaxReader) -> Void in reader.readExpressionList(inner) }
                reader.offer(.nothing)
            } while reader.accept(",")
        }
        return true
    }

    /// ORDER BY after several queries sorts their union: only its names can be used.
    mutating func readOrderBy(_ block: Int, sortsResult: Bool = false, followers keywords: [String] = CompletionKeywords.afterOrderBy) {
        next()
        readBy()
        var context = ExpressionContext(clause: .orderBy, block: block)
        context.followers = keywords
        context.sortsSetOperation = sortsResult
        readSortKeys(context)
    }

    mutating func readLimit(followers keywords: [String]) {
        next()
        repeat {
            offer(.nothing)
            if source.kind(at: index) == .number || source.kind(at: index) == .variable || word == "?" || (isName && word != "OFFSET") { next() }
            offer(.keywords, keywords)
        } while accept(",")
    }

    /// `INTO OUTFILE '…' FORMAT AS CSV PROPERTIES (…)`.
    private mutating func readInto(_ block: Int) {
        next()
        offer(.keywords, CompletionKeywords.intoTargets)
        if accept("OUTFILE") { offer(.nothing) }
        var hasFormat = false
        while !atEnd, word != ")", !endsParentheses, !startsStatement {
            let current = word
            skipAnything()
            switch current {
            case "FORMAT": offer(.keywords, ["AS"])
            case "AS": offer(.keywords, CompletionKeywords.outfileFormats)
            case "PROPERTIES": offer(.nothing)
            case _ where hasFormat: offer(.keywords, ["PROPERTIES"])
            default: offer(.keywords, CompletionKeywords.outfileOptions)
            }
            if current == "AS" { hasFormat = true }
        }
    }
}
