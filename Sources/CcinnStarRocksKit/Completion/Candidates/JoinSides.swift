import Foundation

/// The two sides of the JOIN whose condition the cursor is in, found in the tokens. JOIN binds tighter than the comma, and a
/// parenthesised join is one side. A condition belongs to the JOIN right before it: what is joined is one relation, so joins
/// do not nest without parentheses.
struct JoinSides: Equatable {
    /// Where the sources of both sides start, and where those of the right side do (text offsets).
    let start: Int
    let right: Int

    /// A source a condition here can name, before `limit`.
    func contains(_ source: SQLOutline.Source, before limit: Int) -> Bool {
        source.range.lowerBound >= start && source.range.upperBound <= limit
    }

    func isRight(_ source: SQLOutline.Source) -> Bool { source.range.lowerBound >= right }

    /// Of the ON or USING the cursor is after; `nil` when there is none in its block.
    static func ofCondition(in context: CompletionContext) -> JoinSides? {
        let reader = Reader(context)
        guard let condition = reader.conditionAroundCursor() else { return nil }
        return reader.sides(endingAt: condition, isOpen: true)
    }

    /// Of a join that is only being written: `JOIN |`, `JOIN [BROADCAST] |`. Its right side is what comes.
    static func ofNextJoin(in context: CompletionContext) -> JoinSides? {
        let reader = Reader(context)
        guard let join = reader.joinBeforeCursor() else { return nil }
        return reader.sides(endingAt: join, isOpen: false)
    }

    private struct Reader {
        let context: CompletionContext
        /// The first token of the cursor's block, and the first that does not end before the cursor.
        let lower: Int
        let upper: Int

        init(_ context: CompletionContext) {
            self.context = context
            let blockStart = context.block?.range.lowerBound ?? 0
            lower = context.tokenIndex(at: blockStart)
            upper = max(lower, context.tokenIndex(at: context.cursor))
        }

        // MARK: Tokens

        private var tokens: [SQLToken] { context.tokens }

        private func word(_ index: Int) -> String {
            guard tokens.indices.contains(index) else { return "" }
            switch tokens[index].kind {
            case .keyword, .identifier:
                // `t.on`
                return index > 0 && context.isPunctuation(tokens[index - 1], 0x2E) ? "" : context.lexer.text(of: tokens[index]).uppercased()
            case .punctuation:
                if context.isPunctuation(tokens[index], 0x28) { return "(" }
                if context.isPunctuation(tokens[index], 0x29) { return ")" }
                return context.isPunctuation(tokens[index], 0x2C) ? "," : ""
            case .operator:
                return context.lexer.text(of: tokens[index])
            default:
                return ""
            }
        }

        /// Words a list of sources starts after.
        private static let listStarts: Set<String> = ["FROM", "UPDATE", "INTO", "OVERWRITE", "TABLE"]
        /// Words that end a list of sources.
        private static let listEnds: Set<String> = [
            "WHERE", "GROUP", "HAVING", "QUALIFY", "ORDER", "LIMIT", "SET", "SELECT", "UNION", "EXCEPT", "INTERSECT", "MINUS",
        ]

        /// The list of sources starts after this word: `FROM`, and `USING` of a DELETE.
        private func startsList(_ index: Int) -> Bool {
            Self.listStarts.contains(word(index)) || (word(index) == "USING" && word(index + 1) != "(")
        }

        // MARK: The condition at the cursor

        /// The ON or USING around the cursor, however many parentheses of an expression are between.
        func conditionAroundCursor() -> Int? {
            var depth = 0
            for index in stride(from: upper - 1, through: lower, by: -1) {
                switch word(index) {
                case ")": depth += 1
                case "(": depth = max(0, depth - 1)
                case "ON" where depth == 0, "USING" where depth == 0: return index
                case let word where depth == 0 && Self.listEnds.contains(word): return nil
                default: break
                }
            }
            return nil
        }

        /// The JOIN right before the cursor, or before the hint that is.
        func joinBeforeCursor() -> Int? {
            var index = upper - 1
            if word(index) == "]" {
                // A hint is one word.
                let opening = (max(lower, index - 3)..<max(lower, index)).last { word($0) == "[" }
                guard let opening else { return nil }
                index = opening - 1
            }
            return word(index) == "JOIN" ? index : nil
        }

        // MARK: Sides

        /// The sides of the join whose ON (or, not yet open, whose JOIN) is at `end`.
        func sides(endingAt end: Int, isOpen: Bool) -> JoinSides {
            let first = startOfReferences(before: end)
            let join = isOpen ? lastJoin(from: first, to: end) : nil
            return JoinSides(start: offset(first), right: join.map(offset) ?? context.cursor)
        }

        private func offset(_ index: Int) -> Int { tokens.indices.contains(index) ? tokens[index].range.lowerBound : context.cursor }

        /// Where the joined tables around `end` start: after FROM, a comma, or the parenthesis that holds them.
        private func startOfReferences(before end: Int) -> Int {
            var depth = 0
            for index in stride(from: end - 1, through: lower, by: -1) {
                switch word(index) {
                case ")": depth += 1
                case "(":
                    if depth == 0 { return index + 1 }
                    depth -= 1
                case "," where depth == 0: return index + 1
                default: if depth == 0, startsList(index) { return index + 1 }
                }
            }
            return lower
        }

        /// The JOIN nearest to `end`.
        private func lastJoin(from first: Int, to end: Int) -> Int? {
            var depth = 0
            for index in stride(from: end - 1, through: first, by: -1) {
                switch word(index) {
                case ")": depth += 1
                case "(": depth -= 1
                case "JOIN" where depth == 0: return index
                default: break
                }
            }
            return nil
        }
    }
}
