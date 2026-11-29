/// Reads a script statement by statement, and finds exactly the ranges `SQLStatementSplitter.split` does, from the units
/// alone: no tokens are needed for it. It can stop anywhere between two steps, and go on later from the state it stopped in.
struct SQLStatementScanner {
    /// Where the scan stands. What follows depends on the units from `index` on alone, and on whether there is text yet.
    struct State: Sendable, Equatable {
        /// The next unit to read.
        var index = 0
        /// The statement read so far, from its first token to its last token or the last comment behind; `nil` as long as
        /// there is none, only comments and blanks. Without its `;`.
        var statement: Range<Int>?
    }

    enum Event: Equatable {
        /// A `;`, and the statement it ends, unless that is empty.
        case statementEnd(Range<Int>?)
        /// The limit is reached.
        case paused
        /// The end of the script, and the statement it ends, unless that is empty.
        case end(Range<Int>?)
    }

    private let lexer: SQLLexer
    private(set) var state: State

    init(units: [UInt16], state: State = State()) {
        lexer = SQLLexer(units: units)
        self.state = state
    }

    /// Reads up to the next `;`, or the first place between two steps from `limit` on.
    mutating func next(stoppingAt limit: Int) -> Event {
        let units = lexer.units
        let count = units.count
        var index = state.index
        var start = state.statement?.lowerBound
        var end = state.statement?.upperBound ?? 0

        while index < count {
            if index >= limit {
                state = State(index: index, statement: Self.range(start, end))
                return .paused
            }
            let from = index
            switch units[index] {
            case 0x3B: // ;
                state = State(index: index + 1)
                return .statementEnd(Self.range(start, end))
            case let unit where SQLLexer.isDropped(unit):
                index += 1
                continue
            case 0x2D where index + 1 < count && units[index + 1] == 0x2D: // --
                index = lexer.endOfLine(from: index)
                if start != nil { end = index }
                continue
            case 0x2F where index + 1 < count && units[index + 1] == 0x2A: // /*
                index = lexer.endOfBlockComment(from: index)
                if start != nil { end = index }
                continue
            case 0x27, 0x22: // ' "
                index = lexer.endOfQuoted(from: index, quote: units[from], backslashEscapes: true)
            case 0x60: // `
                index = lexer.endOfQuoted(from: index, quote: 0x60, backslashEscapes: false)
            default:
                index += 1
            }
            if start == nil { start = from }
            end = index
        }
        state = State(index: index, statement: Self.range(start, end))
        return .end(state.statement)
    }

    private static func range(_ start: Int?, _ end: Int) -> Range<Int>? {
        start.map { (start: Int) -> Range<Int> in start..<max(start, end) }
    }
}
