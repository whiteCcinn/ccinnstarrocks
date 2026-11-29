import Foundation

/// Function calls, windows, and the types named in expressions.
extension SyntaxReader {
    /// `name(…)`, the name being here.
    mutating func readCall(_ name: String, _ state: inout ExpressionState, _ context: ExpressionContext) {
        next()
        readArguments(of: name, isQualified: false, &state, context)
    }

    /// The arguments of a call, in parentheses.
    mutating func readArguments(of name: String, isQualified: Bool, _ state: inout ExpressionState, _ context: ExpressionContext) {
        let call = name.uppercased()
        let known = isQualified ? "" : call
        var arguments = ExpressionContext(clause: context.clause, block: context.block)
        arguments.call = call
        arguments.startsItem = false
        arguments.openers = CompletionKeywords.callOpeners[known] ?? []
        arguments.followers = CompletionKeywords.callFollowers[known] ?? []
        readParentheses { (reader: inout SyntaxReader) -> Void in reader.readArguments(known, arguments) }
        state.finishOperand(call: known)
        guard CompletionKeywords.aggregates.contains(known) else { return }
        // `SUM(a) OVER (…)` is no aggregate.
        if word != "OVER" { aggregates += 1 }
    }

    private mutating func readArguments(_ call: String, _ context: ExpressionContext) {
        var context = context
        if CompletionKeywords.callsWithUnit.contains(call) {
            readUnitArgument(call == "EXTRACT" ? CompletionKeywords.dateParts : CompletionKeywords.intervalUnits, followers: context.followers)
            context.followers = []
        }
        if startsQuery(in: context) {
            readQueryOrList(context)
            return
        }
        repeat {
            readExpression(context)
            context.openers = []
            if word == "FROM" { context.takesConditions = false }
        } while readArgumentSeparator(call, context)
    }

    private mutating func readUnitArgument(_ units: [String], followers: [String]) {
        offer(.intervalUnit, units)
        if CompletionKeywords.intervalUnitWords.contains(word) || isName { next() }
        offer(.keywords, followers)
    }

    /// Reads what separates arguments: a comma, or the words a call has instead; `false` at the end of the arguments.
    private mutating func readArgumentSeparator(_ call: String, _ context: ExpressionContext) -> Bool {
        switch word {
        case ",":
            next()
            if call == "CONVERT" { readDataType(CompletionKeywords.castTypes) }
        case "AS":
            next()
            readDataType(CompletionKeywords.castTypes)
            offer(.nothing)
        case "SEPARATOR":
            readSeparator()
        case "ORDER" where CompletionKeywords.callsWithOrder.contains(call):
            readOrderOfArguments(context)
            if word == "SEPARATOR" { readSeparator() }
        case "IGNORE" where CompletionKeywords.windowFunctions.contains(call):
            next()
            offer(.keywords, ["NULLS"])
            accept("NULLS")
            offer(.keywords)
        case "FROM" where CompletionKeywords.callsWithFrom.contains(call):
            next()
        default:
            if atEnd || word == ")" || endsParentheses { return false }
            readAnything(context.block)
        }
        return true
    }

    /// `SUM(a) FILTER (WHERE b)`.
    mutating func readFilter(_ context: ExpressionContext) {
        next()
        offer(.nothing)
        readParentheses { (reader: inout SyntaxReader) -> Void in
            reader.offer(.keywords, ["WHERE"])
            guard reader.accept("WHERE") else { return }
            reader.readExpression(ExpressionContext(clause: .where, block: context.block))
        }
    }

    /// `GROUP_CONCAT(… ORDER BY a DESC)`.
    private mutating func readOrderOfArguments(_ context: ExpressionContext) {
        next()
        readBy()
        var keys = context
        keys.startsItem = true
        keys.followers = context.call == "GROUP_CONCAT" ? ["SEPARATOR"] : []
        readSortKeys(keys)
    }

    private mutating func readSeparator() {
        next()
        offer(.nothing)
        if source.isString(at: index) { next() }
        offer(.nothing)
    }

    /// BY after GROUP, ORDER or PARTITION.
    mutating func readBy() {
        offer(.keywords, ["BY"])
        accept("BY")
    }

    // MARK: Windows

    /// OVER and what follows it.
    mutating func readOver(_ state: inout ExpressionState, _ context: ExpressionContext) {
        next()
        offer(.nothing)
        if word == "(" { readWindow(context) }
        state.call = nil
    }

    /// `( [PARTITION BY …] [ORDER BY …] [frame] )`.
    mutating func readWindow(_ context: ExpressionContext) {
        readParentheses { (reader: inout SyntaxReader) -> Void in
            reader.offer(.keywords, CompletionKeywords.windowClauses)
            reader.readWindowSpecification(block: context.block)
        }
    }

    private mutating func readWindowSpecification(block: Int) {
        var keys = ExpressionContext(clause: .window, block: block)
        while !atEnd, word != ")" {
            switch word {
            case "PARTITION":
                next()
                readBy()
                keys.followers = CompletionKeywords.windowClauses.filter { $0 != "PARTITION BY" }
                readExpressionList(keys)
            case "ORDER":
                next()
                readBy()
                keys.followers = CompletionKeywords.windowClauses.filter { !$0.hasSuffix(" BY") }
                readSortKeys(keys)
            case "ROWS", "RANGE":
                next()
                offer(.keywords, CompletionKeywords.windowFrameStarts)
                readWindowFrame()
            default:
                if isName {
                    next()
                    offer(.keywords, CompletionKeywords.windowClauses)
                } else if endsParentheses, word != "ORDER" {
                    return
                } else {
                    skipAnything()
                }
            }
        }
    }

    private mutating func readWindowFrame() {
        // A frame of one bound has no AND, and neither has one of two.
        var awaitsAnd = false
        while !atEnd, word != ")" {
            if let phrase = acceptPhrase(CompletionKeywords.windowFrames) {
                switch phrase {
                case "BETWEEN", "AND":
                    awaitsAnd = phrase == "BETWEEN"
                    offer(.keywords, CompletionKeywords.windowFrameBounds)
                default:
                    offer(.keywords, awaitsAnd ? ["AND"] : [])
                }
            } else if endsParentheses {
                return
            } else {
                skipAnything()
                offer(.keywords, ["PRECEDING", "FOLLOWING"])
            }
        }
    }

    // MARK: Types

    /// A data type with its length and the words that belong to it. What follows it is the caller's.
    mutating func readDataType(_ types: [String]) {
        offer(.dataType, types)
        let first = word
        let isType = CompletionKeywords.typeWords.contains(first) || (isName && !CompletionKeywords.columnAttributes.phrases.starts.contains(first))
        guard isType else { return }
        next()
        if CompletionKeywords.nestedTypes.contains(first), word.hasPrefix("<") {
            skipTypeArguments()
        } else if first == "SIGNED" || first == "UNSIGNED" {
            if word == "INTEGER" || word == "INT" { next() }
        }
        skipParentheses()
    }

    /// `<INT>`, `<INT, ARRAY<INT>>`, `<a INT, b STRING>`: up to the `>` that closes it. A type starts where the tokens end.
    mutating func skipTypeArguments() {
        var open = 0
        repeat {
            let current = word
            guard !atEnd, current != ";", !endsParentheses else { break }
            for character in current {
                if character == "<" { open += 1 }
                if character == ">" { open -= 1 }
            }
            next()
        } while open > 0
        if open > 0 { offer(.dataType, CompletionKeywords.dataTypes) }
    }
}
