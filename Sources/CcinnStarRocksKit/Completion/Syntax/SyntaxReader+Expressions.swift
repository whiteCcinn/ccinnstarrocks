import Foundation

/// Where an expression stands: what may start and follow its operands.
struct ExpressionContext {
    var clause: CompletionPosition.Clause
    var block: Int
    /// What may follow the finished expression: the likeliest first.
    var followers: [String] = []
    /// Offered before everything else where the expression starts (`DISTINCT`, `SELECT`).
    var openers: [String] = []
    var call: String?
    var startsItem = true
    /// `ON |`: whole conditions may stand here.
    var isJoinCondition = false
    /// The column whose values are written here (`IN (…)`, `SET a = …`).
    var comparedWith: [String]?
    var isEquality = false
    /// The expression is an item of the list in `SyntaxReader.listed`.
    var isListItem = false
    /// Sorts the rows of a set operation, whose names are those of its first branch.
    var sortsSetOperation = false

    /// A condition may stand here, not only a value (`EXTRACT(YEAR FROM |`).
    var takesConditions = true

    /// The expression is a condition, not an argument in one.
    var isCondition: Bool { call == nil && (clause == .on || clause == .where || clause == .having || clause == .qualify) }
}

/// What an expression turned out to be.
struct ExpressionSummary {
    /// The name the whole expression is.
    var path: [String]?
    /// `*` or `t.*`.
    var star: [String]?
    var isEmpty = true
    var hasAggregate = false
}

/// How far an expression is read: an alternation of operands and what joins them.
struct ExpressionState {
    /// A CASE whose END has not been read, with what it interrupts.
    struct OpenCase {
        enum Part { case value, when, then, otherwise }

        var part = Part.value
        /// `CASE column WHEN |`.
        var column: [String]?
        var isCompared: Bool
        var sideOperands: Int
    }

    var expectsOperand = true
    /// No operand or operator has been read.
    var isAtStart = true
    var startsItem: Bool
    var comparedWith: [String]?
    var isEquality: Bool
    /// A comparison of the current predicate has begun (`a = |`).
    var isCompared = false
    /// Operands read on this side of the comparison: a side of one operand can be a column.
    var sideOperands = 0
    /// The last operand, when it is a column.
    var column: [String]?
    /// The block of the last operand, when it is a subquery.
    var subquery: Int?
    /// The last operand, when it is a call.
    var call: String?
    var endsWithString = false
    /// `a IS NULL |`, `a IN (1) |`: no operator of values follows.
    var endsPredicate = false
    /// `SET a = DEFAULT |`: nothing joins it with other operands.
    var isDefault = false
    /// `BETWEEN a |`: the next AND belongs to it. The column tested, if any.
    var awaitsBetweenAnd = false
    var betweenColumn: [String]?
    /// `INTERVAL 1 |`: a unit follows.
    var awaitsUnit = false
    var cases: [OpenCase] = []
    var summary = ExpressionSummary()

    init(_ context: ExpressionContext) {
        startsItem = context.startsItem
        comparedWith = context.comparedWith
        isEquality = context.isEquality
    }

    /// An operand has been read.
    mutating func finishOperand(column path: [String]? = nil, subquery block: Int? = nil, call name: String? = nil, isString: Bool = false) {
        expectsOperand = false
        isAtStart = false
        startsItem = false
        summary.isEmpty = false
        sideOperands += 1
        column = sideOperands == 1 ? path : nil
        subquery = block
        call = name
        endsWithString = isString
        endsPredicate = false
        isDefault = false
        comparedWith = nil
        isEquality = false
    }

    /// An operator has been read: the other side of a comparison with `column`, or more of the same side.
    mutating func expectOperand(comparedWith path: [String]? = nil, isEquality equality: Bool = false, isComparison: Bool = false) {
        expectsOperand = true
        isAtStart = false
        startsItem = false
        comparedWith = path
        isEquality = path != nil && equality
        summary.path = nil
        summary.star = nil
        summary.isEmpty = false
        if isComparison {
            isCompared = true
            sideOperands = 0
        }
    }

    /// AND, OR, WHEN, …: the next predicate starts.
    mutating func expectPredicate(startsItem starts: Bool = true) {
        expectOperand()
        isCompared = false
        sideOperands = 0
        startsItem = starts
        awaitsUnit = false
        awaitsBetweenAnd = false
    }

    /// A sign, `!`, a placeholder's colon: the operand to come is no plain column.
    mutating func prefixOperand() {
        isAtStart = false
        startsItem = false
        sideOperands += 1
    }

    /// A condition may start or end here: its operators come before those of a value.
    func isCondition(in context: ExpressionContext) -> Bool {
        guard let part = cases.last?.part else { return context.isCondition }
        return part == .when && cases.last?.column == nil
    }
}

extension SyntaxReader {
    /// Reads an expression up to what cannot belong to it: a comma, `)`, AS, an alias, the next clause.
    @discardableResult
    mutating func readExpression(_ context: ExpressionContext) -> ExpressionSummary {
        let aggregatesBefore = aggregates
        var state = ExpressionState(context)
        while true {
            if atEnd {
                offerInExpression(state, context)
                break
            }
            let goesOn: Bool = state.expectsOperand ? readOperand(&state, context) : readContinuation(&state, context)
            if !goesOn { break }
        }
        state.summary.hasAggregate = aggregates > aggregatesBefore
        return state.summary
    }

    /// Comma-separated expressions, each with what `suffix` reads after it (a sort direction).
    mutating func readExpressionList(_ context: ExpressionContext, suffix: (inout SyntaxReader) -> Void = { _ in }) {
        let outerList = listed
        listed = []
        var context = context
        context.isListItem = true
        repeat {
            let summary = readExpression(context)
            if let path = summary.path { listed.append(path) }
            suffix(&self)
            context.openers = []
        } while accept(",")
        listed = outerList
    }

    /// `a ASC, b DESC NULLS LAST`.
    mutating func readSortKeys(_ context: ExpressionContext) {
        let followers = context.followers
        var context = context
        context.followers = CompletionKeywords.sortDirections + followers
        readExpressionList(context) { (reader: inout SyntaxReader) -> Void in
            if reader.accept("ASC") || reader.accept("DESC") { reader.offer(.keywords, CompletionKeywords.nullOrders + followers) }
            guard reader.accept("NULLS") else { return }
            reader.offer(.keywords, ["FIRST", "LAST"])
            if !reader.accept("FIRST") { reader.accept("LAST") }
            reader.offer(.keywords, followers)
        }
    }

    // MARK: Positions

    private mutating func offerInExpression(_ state: ExpressionState, _ context: ExpressionContext) {
        guard found == nil else { return }
        guard state.expectsOperand else {
            offer(state.awaitsUnit ? .intervalUnit : .keywords, continuationKeywords(state, context), block: nil)
            return
        }
        var operand = CompletionPosition.Operand(clause: context.clause, startsItem: state.startsItem)
        operand.comparedWith = state.comparedWith
        operand.isEquality = state.isEquality
        operand.call = context.call
        operand.ordersSetOperation = context.sortsSetOperation
        if context.isListItem { operand.listed = listed }
        let isJoinCondition = context.isJoinCondition && state.isAtStart
        offer(isJoinCondition ? .joinCondition(operand) : .operand(operand), operandKeywords(state, context),
              block: context.sortsSetOperation ? context.block : nil)
    }

    private func operandKeywords(_ state: ExpressionState, _ context: ExpressionContext) -> [String] {
        var keywords: [String] = state.isAtStart ? context.openers : []
        if state.cases.last?.part == .value, state.sideOperands == 0 { keywords.append("WHEN") }
        if state.isAtStart, takesDefault(context) { keywords.append("DEFAULT") }
        if state.startsItem, state.isCondition(in: context) {
            keywords += CompletionKeywords.predicateStarters
        } else if state.isCompared, state.sideOperands == 0, !state.awaitsUnit {
            keywords += CompletionKeywords.comparandStarters
        } else if state.sideOperands > 0 || !context.takesConditions {
            keywords += CompletionKeywords.operandStarters
        } else {
            keywords += CompletionKeywords.valueStarters
        }
        return keywords
    }

    /// `SET a = |`, `INSERT INTO t VALUES (|`.
    private func takesDefault(_ context: ExpressionContext) -> Bool {
        guard context.call == nil, blocks.indices.contains(context.block) else { return false }
        return context.clause == .set || (context.clause == .values && blocks[context.block].verb == .insert)
    }

    private func continuationKeywords(_ state: ExpressionState, _ context: ExpressionContext) -> [String] {
        if state.awaitsUnit { return CompletionKeywords.intervalUnits }
        if state.awaitsBetweenAnd { return ["AND"] }
        if state.summary.star != nil { return context.followers.filter { $0 != "AS" } + (context.call == nil ? ["EXCLUDE"] : []) }
        if state.isDefault { return context.followers }
        let followers: [String]
        switch state.cases.last?.part {
        case .value: followers = ["WHEN"]
        case .when: followers = ["THEN"]
        case .then: followers = ["WHEN", "ELSE", "END"]
        case .otherwise: followers = ["END"]
        case nil: followers = context.followers
        }
        var comparisons: [String] = state.endsPredicate ? [] : CompletionKeywords.comparisons
        var logical: [String] = CompletionKeywords.logicalOperators
        if !context.takesConditions { (comparisons, logical) = ([], []) }
        var keywords: [String] = []
        if let call = state.call, CompletionKeywords.windowFunctions.contains(call) { keywords += ["OVER", "IGNORE NULLS"] }
        if !state.isCondition(in: context) {
            keywords += followers + comparisons + logical
        } else if !state.isCompared {
            keywords += comparisons + logical + followers
        } else if state.cases.isEmpty {
            keywords += logical + followers + comparisons
        } else {
            keywords += followers + logical + comparisons
        }
        if !state.endsPredicate { keywords += CompletionKeywords.otherOperators }
        if let call = state.call, CompletionKeywords.aggregates.contains(call) { keywords += ["OVER", "FILTER"] }
        return keywords
    }

    // MARK: Operands

    /// Reads what starts an operand, or a whole one; `false` when what is here ends the expression.
    private mutating func readOperand(_ state: inout ExpressionState, _ context: ExpressionContext) -> Bool {
        switch source.kind(at: index) {
        case .string:
            while source.isString(at: index) { next() }
            state.finishOperand(isString: true)
        case .number where source.isName(at: index):
            return readWordOfOperand(&state, context)
        case .number, .variable:
            next()
            state.finishOperand()
        case .operator:
            return readOperatorBeforeOperand(&state, context)
        case .punctuation:
            return readPunctuationBeforeOperand(&state, context)
        case .identifier, .keyword, .quotedIdentifier:
            return readWordOfOperand(&state, context)
        case .comment, nil:
            next()
        }
        return true
    }

    /// `*` is an operand where one starts an item, `?` always, `[1, 2]` an array; a closing bracket ends the expression; a
    /// sign or anything else leaves the operand to come.
    private mutating func readOperatorBeforeOperand(_ state: inout ExpressionState, _ context: ExpressionContext) -> Bool {
        switch word {
        case "]" where depth > 0, "}" where depth > 0:
            return false
        case "[", "{":
            readBracketed(context)
            state.finishOperand()
        case "*" where state.isAtStart:
            next()
            state.finishOperand()
            state.summary.star = []
        case "?":
            next()
            state.finishOperand()
        case "=", "<", ">", "<=", ">=", "<>", "!=", "<=>":
            next()
            state.expectOperand(isComparison: true)
        default:
            next()
            state.prefixOperand()
        }
        return true
    }

    /// `[1, 2]`, `{'a': 1}`, the subscript in `a[1]`, and ODBC's `{fn NOW()}`.
    private mutating func readBracketed(_ context: ExpressionContext) {
        var inner = ExpressionContext(clause: context.clause, block: context.block)
        inner.startsItem = false
        readBrackets { (reader: inout SyntaxReader) -> Void in
            if CompletionKeywords.escapeWords.contains(reader.word) { reader.next() }
            while true {
                reader.readExpression(inner)
                if reader.accept(",") { continue }
                if reader.atEnd || reader.closesBrackets || reader.word == ")" || reader.endsParentheses { return }
                reader.readAnything(inner.block)
            }
        }
    }

    private mutating func readPunctuationBeforeOperand(_ state: inout ExpressionState, _ context: ExpressionContext) -> Bool {
        switch word {
        case "(":
            readGroup(&state, context)
            return true
        case ")" where depth == 0, ".":
            next()
            return true
        default:
            return false
        }
    }

    private mutating func readWordOfOperand(_ state: inout ExpressionState, _ context: ExpressionContext) -> Bool {
        let current = word
        if !state.cases.isEmpty, readCaseWord(current, &state) { return true }
        if readOperandPrefix(current, &state) { return true }
        if current == "EXISTS" {
            next()
            offer(.nothing)
            readQueryParentheses(context)
            state.finishOperand()
            state.isCompared = true
            state.endsPredicate = true
            return true
        }
        if CompletionKeywords.nestedTypes.contains(current), word(after: 1).hasPrefix("<") {
            // `ARRAY<INT>[1]`, `MAP<INT, INT>{1: 2}`: the value follows its type.
            next()
            skipTypeArguments()
            return true
        }
        return readNameOrWord(current, &state, context)
    }

    /// Words before an operand: CASE, NOT, INTERVAL, DISTINCT, …. An operator where an operand should be is skipped.
    private mutating func readOperandPrefix(_ current: String, _ state: inout ExpressionState) -> Bool {
        switch current {
        case "CASE":
            state.cases.append(ExpressionState.OpenCase(isCompared: state.isCompared, sideOperands: state.sideOperands))
            state.expectPredicate(startsItem: false)
        case "NOT":
            state.isAtStart = false
        case "INTERVAL":
            state.expectOperand()
            state.awaitsUnit = true
        case "AND", "OR":
            state.expectPredicate()
        default:
            guard CompletionKeywords.operandPrefixes.contains(current) else { return false }
            state.isAtStart = false
        }
        next()
        return true
    }

    private mutating func readNameOrWord(_ current: String, _ state: inout ExpressionState, _ context: ExpressionContext) -> Bool {
        if current == "ROW", word(after: 1) == "(" {
            next()
            readGroup(&state, context)
            return true
        }
        if word(after: 1) == "(", source.isName(at: index) || CompletionKeywords.callableReserved.contains(current) {
            readCall(source.name(at: index), &state, context)
            return true
        }
        if source.isName(at: index) {
            if source.isString(at: index + 1), isLiteralPrefix(current) {
                next()
                return true
            }
            readPathOperand(&state, context)
            return true
        }
        if CompletionKeywords.literalWords.contains(current) {
            next()
            state.finishOperand()
            state.isDefault = current == "DEFAULT"
            return true
        }
        // `WHERE | IN (SELECT …)`: the operand is still to be written.
        guard CompletionKeywords.operatorWords.contains(current) else { return false }
        state.finishOperand()
        return true
    }

    /// `DATE '…'`.
    private func isLiteralPrefix(_ current: String) -> Bool {
        source.kind(at: index) != .quotedIdentifier && CompletionKeywords.literalPrefixes.contains(current)
    }

    /// `[[[catalog.]db.]t.]column`, `t.*`, `db.f(…)`.
    private mutating func readPathOperand(_ state: inout ExpressionState, _ context: ExpressionContext) {
        let path = readPath(of: .column)
        if word == "(", path.isComplete, let name = path.parts.last {
            readArguments(of: name, isQualified: path.parts.count > 1, &state, context)
            return
        }
        let isWhole = state.isAtStart
        if !path.isComplete, word == "*" {
            next()
            state.finishOperand()
            if isWhole { state.summary.star = path.parts }
            return
        }
        state.finishOperand(column: path.isComplete ? path.parts : nil)
        if isWhole, path.isComplete { state.summary.path = path.parts }
        if !path.isComplete, isWhole { state.summary.isEmpty = true }
    }

    // MARK: Between operands

    /// Reads what may follow an operand; `false` when what is here ends the expression.
    private mutating func readContinuation(_ state: inout ExpressionState, _ context: ExpressionContext) -> Bool {
        switch source.kind(at: index) {
        case .operator:
            return readOperator(&state, context)
        case .string where state.endsWithString:
            next()
            return true
        case .punctuation:
            switch word {
            case ")" where depth == 0:
                next()
                return true
            case ".":
                readField(&state)
                return true
            case "(":
                readAnything(context.block)
                return true
            default:
                return false
            }
        case .keyword, .identifier:
            return readWordAfterOperand(&state, context)
        default:
            return false
        }
    }

    /// `f(x).y`, `a[1].y`: a field of a struct, about which nothing is known.
    private mutating func readField(_ state: inout ExpressionState) {
        next()
        offer(.nothing)
        if source.isMember(at: index) { next() }
        state.column = nil
        state.summary.path = nil
    }

    private mutating func readOperator(_ state: inout ExpressionState, _ context: ExpressionContext) -> Bool {
        let text = word
        switch text {
        case "]" where depth > 0, "}" where depth > 0:
            return false
        case "[", "{":
            readBracketed(context)
            // An element is no column, and no bare name.
            state.finishOperand()
            state.summary.path = nil
            state.column = nil
            return true
        default:
            break
        }
        next()
        switch text {
        case "=", "<=>", "<>", "!=":
            state.expectOperand(comparedWith: state.column, isEquality: true, isComparison: true)
        case "<", ">", "<=", ">=":
            state.expectOperand(comparedWith: state.column, isComparison: true)
        case "&&", "||":
            state.expectPredicate()
        case "?":
            break
        default:
            state.expectOperand()
        }
        return true
    }

    private mutating func readWordAfterOperand(_ state: inout ExpressionState, _ context: ExpressionContext) -> Bool {
        let current = word
        if state.awaitsUnit {
            state.awaitsUnit = false
            if CompletionKeywords.intervalUnitWords.contains(current) {
                next()
                return true
            }
        }
        if state.awaitsBetweenAnd, current == "AND" {
            next()
            state.awaitsBetweenAnd = false
            state.expectOperand(comparedWith: state.betweenColumn, isComparison: true)
            return true
        }
        if !state.cases.isEmpty, readCaseWord(current, &state) { return true }
        guard readOperatorWord(current, &state, context) else { return false }
        // `a IS NULL` is no column any more.
        state.summary.path = nil
        return true
    }

    private mutating func readOperatorWord(_ current: String, _ state: inout ExpressionState, _ context: ExpressionContext) -> Bool {
        switch current {
        case "IN": return readIn(&state, context)
        case "OVER":
            readOver(&state, context)
            return true
        case "FILTER" where state.call != nil && (word(after: 1) == "(" || source.isLast(index)):
            readFilter(context)
            return true
        case "UNION", "EXCEPT", "MINUS", "INTERSECT":
            guard let first = state.subquery, depth > 0 else { return false }
            readSetOperations(first: first)
            return true
        default: return readPlainOperator(current, &state)
        }
    }

    /// The operators that are words, without parentheses of their own.
    private mutating func readPlainOperator(_ current: String, _ state: inout ExpressionState) -> Bool {
        switch current {
        case "AND", "OR":
            next()
            state.expectPredicate()
        case "IS":
            next()
            offer(.keywords, CompletionKeywords.afterIs.texts)
            _ = acceptPhrase(CompletionKeywords.afterIs)
            state.isCompared = true
            state.endsPredicate = true
            // `a IS NULL = b` compares a truth value.
            state.column = nil
        case "NOT":
            next()
            offer(.keywords, CompletionKeywords.afterNot)
        case "LIKE", "REGEXP", "RLIKE":
            next()
            state.expectOperand(comparedWith: state.column, isComparison: true)
        case "MATCH", "MATCH_ANY", "MATCH_ALL":
            // Not reserved: an alias, unless a pattern follows.
            guard source.isLast(index) || source.isString(at: index + 1) else { return false }
            next()
            state.expectOperand(comparedWith: state.column, isComparison: true)
        case "BETWEEN":
            next()
            state.betweenColumn = state.column
            state.expectOperand(comparedWith: state.column, isComparison: true)
            state.awaitsBetweenAnd = true
        case "DIV", "MOD", "BITSHIFTLEFT", "BITSHIFTRIGHT", "BITSHIFTRIGHTLOGICAL":
            next()
            state.expectOperand()
        case "COLLATE":
            next()
            offer(.nothing)
            next()
        case "IGNORE" where state.call != nil && (word(after: 1) == "NULLS" || source.isLast(index)):
            next()
            offer(.keywords, ["NULLS"])
            accept("NULLS")
            offer(.keywords, ["OVER"])
        default:
            return false
        }
        return true
    }

    /// WHEN, THEN, ELSE and END of the innermost CASE.
    private mutating func readCaseWord(_ current: String, _ state: inout ExpressionState) -> Bool {
        guard var open = state.cases.popLast() else { return false }
        switch current {
        case "WHEN":
            if open.part == .value, !state.expectsOperand { open.column = state.column }
            open.part = .when
            state.expectPredicate()
            if let column = open.column {
                state.expectOperand(comparedWith: column, isEquality: true, isComparison: true)
            }
        case "THEN":
            open.part = .then
            state.expectPredicate(startsItem: false)
        case "ELSE":
            open.part = .otherwise
            state.expectPredicate(startsItem: false)
        case "END":
            next()
            state.expectPredicate(startsItem: false)
            state.isCompared = open.isCompared
            state.sideOperands = open.sideOperands
            state.finishOperand()
            return true
        default:
            state.cases.append(open)
            return false
        }
        next()
        state.cases.append(open)
        return true
    }

    /// `a IN (…)`.
    private mutating func readIn(_ state: inout ExpressionState, _ context: ExpressionContext) -> Bool {
        next()
        offer(.nothing)
        guard word == "(" else {
            state.expectOperand()
            return true
        }
        readValues(comparedWith: state.column, context)
        state.finishOperand()
        state.isCompared = true
        state.endsPredicate = true
        return true
    }

    /// The parentheses of IN: a query, or values of the column tested.
    private mutating func readValues(comparedWith column: [String]?, _ context: ExpressionContext) {
        var values = ExpressionContext(clause: context.clause, block: context.block)
        values.openers = CompletionKeywords.queryStarters
        values.startsItem = false
        values.comparedWith = column
        values.isEquality = column != nil
        readParentheses { (reader: inout SyntaxReader) -> Void in reader.readQueryOrList(values) }
    }

    // MARK: Parentheses

    /// `( … )` where an operand stands: a subquery, a nested expression, or a row of several.
    private mutating func readGroup(_ state: inout ExpressionState, _ context: ExpressionContext) {
        var inner = context
        inner.followers = []
        inner.openers = CompletionKeywords.queryStarters
        inner.startsItem = state.startsItem
        inner.isJoinCondition = context.isJoinCondition && state.isAtStart
        inner.comparedWith = state.comparedWith
        inner.isEquality = state.isEquality
        inner.isListItem = false
        var subquery: Int?
        readParentheses { (reader: inout SyntaxReader) -> Void in subquery = reader.readQueryOrList(inner) }
        let comparesPredicate = state.startsItem
        state.finishOperand(subquery: subquery)
        // `(a = 1) |`: the predicate may be complete already.
        if comparesPredicate, subquery == nil { state.isCompared = true }
    }

    /// `( SELECT … )` where only a query can stand.
    private mutating func readQueryParentheses(_ context: ExpressionContext) {
        readParentheses { (reader: inout SyntaxReader) -> Void in
            reader.offer(.keywords, CompletionKeywords.queryStarters)
            var inner = ExpressionContext(clause: context.clause, block: context.block)
            inner.startsItem = false
            reader.readQueryOrList(inner)
        }
    }

    /// The content of parentheses in an expression: a query, whose block is returned, or expressions.
    @discardableResult
    mutating func readQueryOrList(_ context: ExpressionContext) -> Int? {
        if startsQuery(in: context) {
            let block = openBlock(.select, nesting: .subquery, parent: context.block)
            readQuery(block)
            closeBlock(block)
            return block
        }
        var items = context
        while true {
            readExpression(items)
            items.openers = []
            if accept(",") { continue }
            if atEnd || word == ")" || endsParentheses { return nil }
            readAnything(context.block)
        }
    }

    /// Passes one token that nobody knows. In parentheses, queries are read all the same.
    mutating func readAnything(_ block: Int) {
        guard word == "(" else {
            next()
            return
        }
        var context = ExpressionContext(clause: .other, block: block)
        context.startsItem = false
        readParentheses { (reader: inout SyntaxReader) -> Void in reader.readQueryOrList(context) }
    }

    /// Reads on where a clause ended before something unknown (an operator is missing, a name is), up to a word that can
    /// end an expression.
    mutating func readUnknown(_ block: Int, followers: [String]) {
        let start = index
        var context = ExpressionContext(clause: .other, block: block)
        context.startsItem = false
        context.followers = followers
        readExpression(context)
        if index == start { readAnything(block) }
        offer(.keywords, followers)
    }

    /// A query starts here.
    func startsQuery(in context: ExpressionContext) -> Bool {
        word == "SELECT" || word == "WITH"
    }
}
