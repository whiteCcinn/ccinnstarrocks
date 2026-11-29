import Foundation

/// A script with its tokens and the ranges of its statements, kept up to date edit by edit: an edit costs what it changes,
/// not the length of the script. At any time they are exactly what `SQLLexer.tokens()` and `SQLStatementSplitter.split`
/// find in the text.
///
/// After an edit, reading starts at a place before it that nothing at or after the edit could have influenced, and stops
/// where the new reading meets the old one behind the edit: from there on both would go on alike, so what follows only
/// moves. An edit that changes how the rest reads (an opening quote) is read to the end; its tokens in portions, since
/// only those on screen are needed at once (`tokenIndices(in:)`, `readOn(_:)`).
public struct SQLIncrementalDocument: Sendable {
    /// The text.
    public private(set) var units: [UInt16]
    /// The ranges of `SQLStatementSplitter.split(text)`.
    public private(set) var statements: [Range<Int>]
    /// The part of the text whose tokens the last edit may have changed. Elsewhere they are what they were, moved.
    public private(set) var lastRead: Range<Int>
    /// How far the tokens are known.
    public private(set) var readLength: Int
    /// The tokens up to `readLength`, `exactCount` of them, and then a run of tokens an earlier text had further behind:
    /// once reading meets one of them, the rest is known.
    private var storage: [SQLToken]
    private var exactCount: Int
    /// Never empty.
    private var marks: [StatementMark]

    /// Where reading statements can start or stop: after a `;`, and now and then in a long statement or comment.
    private struct StatementMark: Sendable {
        var position: Int
        /// The statement as far as it is read there; `nil` before any text of it.
        var statement: Range<Int>?

        var isBetweenStatements: Bool { statement == nil }
    }

    /// How much of the text an edit reads at once.
    public static let readingPortion = 24_000
    /// What is read without a `;` for longer than this gets marks inside.
    private static let markSpacing = 1_024
    /// What a token is never depends on units further behind its end (`1.` is followed by `e+5`, or is not).
    private static let tokenLookahead = 3
    /// The same for a step of reading statements (`-` is followed by `-`, or is not).
    private static let statementLookahead = 1

    public init(_ text: String) {
        self.init(units: Array(text.utf16))
    }

    /// Reads the statements of the whole text, and the tokens of its first `portion` units.
    public init(units: [UInt16], reading portion: Int = .max) {
        self.units = units
        storage = []
        exactCount = 0
        readLength = 0
        lastRead = 0..<0
        statements = []
        marks = [StatementMark(position: 0, statement: nil)]
        readTokens(from: 0, upTo: max(0, portion))
        readStatements(around: 0..<0, replacedBy: units.count)
    }

    public var length: Int { units.count }

    // MARK: Editing

    /// Puts `replacement` in the place of `range`; `false`, and nothing is changed, when the text has no such range.
    /// Tokens behind the edit are read again as far as they change, but no more than `portion` units of them.
    @discardableResult
    public mutating func replace(_ range: Range<Int>, with replacement: [UInt16], reading portion: Int = readingPortion) -> Bool {
        guard range.lowerBound >= 0, range.upperBound <= units.count else { return false }
        units.replaceSubrange(range, with: replacement)
        followTokens(range, replacedBy: replacement.count, portion: portion)
        readStatements(around: range, replacedBy: replacement.count)
        return true
    }

    // MARK: Tokens

    /// As `SQLLexer(text).tokens()`.
    public var tokens: [SQLToken] {
        guard !isRead else { return storage }
        var copy = self
        copy.readOn(.max)
        return copy.storage
    }

    /// The tokens of the whole text are known.
    public var isRead: Bool { readLength == units.count }

    /// The token at `index`, one of `tokenIndices(in:)`.
    public func token(at index: Int) -> SQLToken? { index >= 0 && index < exactCount ? storage[index] : nil }

    /// The tokens that overlap `range`, which are read if they are not known yet.
    public mutating func tokenIndices(in range: Range<Int>) -> Range<Int> {
        if range.upperBound > readLength { readOn(range.upperBound - readLength) }
        let first = Self.partition(storage, 0..<exactCount) { $0.range.upperBound > range.lowerBound }
        let end = Self.partition(storage, first..<exactCount) { $0.range.lowerBound >= range.upperBound }
        return first..<end
    }

    /// Reads `portion` more units, if that many are not read yet.
    public mutating func readOn(_ portion: Int) {
        guard !isRead else { return }
        readTokens(from: exactCount, upTo: limit(from: readLength, portion: max(1, portion), guide: exactCount))
    }

    /// Follows an edit: `edited` of the old text is `count` units of the new one.
    private mutating func followTokens(_ edited: Range<Int>, replacedBy count: Int, portion: Int) {
        let delta = count - edited.count
        let wasRead = exactCount == storage.count && readLength == units.count - delta
        // Tokens an earlier text had are no guide any more up to the end of the edit.
        let stale = Self.partition(storage, exactCount..<storage.count) { $0.range.lowerBound >= edited.upperBound }
        if stale > exactCount { storage.removeSubrange(exactCount..<stale) }

        let isKnown = wasRead || edited.lowerBound < readLength + Self.tokenLookahead
        guard isKnown else {
            // Not read that far yet.
            move(exactCount..<storage.count, by: delta)
            lastRead = edited.lowerBound..<(edited.lowerBound + count)
            return
        }
        let first = firstToken(changedBy: edited.lowerBound)
        // Known tokens behind the edit: reading can meet them.
        let behind = Self.partition(storage, first..<exactCount) { $0.range.lowerBound >= edited.upperBound }
        storage.removeSubrange(first..<behind)
        move(first..<storage.count, by: delta)
        let known = (count: exactCount - (behind - first), length: wasRead ? units.count : readLength + delta)
        exactCount = first
        readLength = first > 0 ? storage[first - 1].range.upperBound : 0
        let editedEnd = edited.lowerBound + count
        readTokens(from: first, upTo: limit(from: editedEnd, portion: portion, guide: known.count), known: known)
    }

    /// Where reading from `position` stops: after `portion` units, or somewhat later if it can meet an earlier text's
    /// tokens there, the first one being at the index `guide`.
    private func limit(from position: Int, portion: Int, guide: Int) -> Int {
        let (limit, overflows) = position.addingReportingOverflow(max(0, portion))
        guard !overflows else { return .max }
        guard guide < storage.count else { return limit }
        let meeting = storage[min(guide + 8, storage.count - 1)].range.upperBound
        return meeting > limit && meeting - limit <= portion ? meeting + 1 : limit
    }

    /// Reads from `readLength`, where the first `first` tokens end, until the reading meets an old token behind the edit,
    /// reaches `limit`, or the end. Those old tokens follow at `first`, moved already. The ones up to the index
    /// `known.count` continue to `known.length`; the others are an earlier text's.
    private mutating func readTokens(from first: Int, upTo limit: Int, known: (count: Int, length: Int)? = nil) {
        let start = readLength
        let lexer = SQLLexer(units: units)
        var next = first
        var isMet = false
        var isCut = false
        let context = max(0, first - SQLLexer.contextLength)
        var read = Array(storage[context..<first])
        let kept = read.count
        lexer.scan(from: start, into: &read) { (token: SQLToken) -> Bool in
            while next < storage.count, storage[next].range.lowerBound < token.range.lowerBound { next += 1 }
            if next < storage.count, storage[next] == token {
                // Behind the same token, reading depends on the units to come alone.
                isMet = true
                return false
            }
            isCut = token.range.upperBound >= limit
            return !isCut
        }
        read.removeFirst(kept)
        let end = read.last?.range.upperBound ?? start
        if isMet {
            read.removeLast()
            let knows = known.map { next < $0.count } ?? false
            lastRead = start..<max(start, storage[next].range.lowerBound)
            storage.replaceSubrange(first..<next, with: read)
            // Met where the old tokens were known: they are up to where they were. Otherwise up to the end.
            exactCount = knows ? (known?.count ?? next) - (next - first) + read.count : storage.count
            readLength = knows ? known?.length ?? units.count : units.count
            return
        }
        // What was known, but not up to the end, is no guide to the end.
        if let known, isCut, known.length < units.count { next = max(next, known.count) }
        if isCut { next = Self.partition(storage, next..<storage.count) { $0.range.lowerBound >= end } } else { next = storage.count }
        storage.replaceSubrange(first..<next, with: read)
        exactCount = first + read.count
        readLength = isCut ? end : units.count
        lastRead = start..<units.count
    }

    /// The first known token that a change of the units from `offset` on can change.
    private func firstToken(changedBy offset: Int) -> Int {
        Self.partition(storage, 0..<exactCount) { $0.range.upperBound + Self.tokenLookahead > offset }
    }

    private mutating func move(_ range: Range<Int>, by delta: Int) {
        guard delta != 0, !range.isEmpty else { return }
        storage.withUnsafeMutableBufferPointer { (buffer: inout UnsafeMutableBufferPointer<SQLToken>) -> Void in
            for index in range { buffer[index] = buffer[index].moved(by: delta) }
        }
    }

    // MARK: Statements

    /// Brings the statements up to date, as `readTokens` does.
    private mutating func readStatements(around edited: Range<Int>, replacedBy count: Int) {
        let delta = count - edited.count
        // The last mark nothing from the edit on has influenced.
        let first = max(0, Self.partition(marks, from: 0) { $0.position + Self.statementLookahead > edited.lowerBound } - 1)
        let origin = marks[first]
        // The first old mark behind the edit, where the new reading can meet the old one.
        var next = Self.partition(marks, from: first + 1) { $0.position >= edited.upperBound }

        var scanner = SQLStatementScanner(units: units, state: SQLStatementScanner.State(index: origin.position, statement: origin.statement))
        var freshMarks: [StatementMark] = []
        var freshStatements: [Range<Int>] = []
        var lastMark = origin.position
        var met: StatementMark?

        reading: while true {
            while next < marks.count, marks[next].position + delta <= scanner.state.index { next += 1 }
            let oldMark = next < marks.count ? marks[next].position + delta : Int.max
            switch scanner.next(stoppingAt: min(oldMark, lastMark + Self.markSpacing)) {
            case let .end(statement):
                if let statement { freshStatements.append(statement) }
                break reading
            case let .statementEnd(statement):
                if let statement { freshStatements.append(statement) }
            case .paused:
                break
            }
            let mark = StatementMark(position: scanner.state.index, statement: scanner.state.statement)
            while next < marks.count, marks[next].position + delta < mark.position { next += 1 }
            if next < marks.count, marks[next].position + delta == mark.position, marks[next].isBetweenStatements == mark.isBetweenStatements {
                met = mark
                break reading
            }
            freshMarks.append(mark)
            lastMark = mark.position
        }
        replaceStatements(from: origin.statement?.lowerBound ?? origin.position, with: freshStatements, meeting: met, at: next, delta: delta)
        replaceMarks((first + 1)..<(met == nil ? marks.count : next), with: freshMarks, meeting: met, delta: delta)
    }

    /// Puts `fresh` in the place of the old statements from `start` up to the mark `next` where the new reading met the old
    /// one (`nil`: it did not), and moves the rest. Uses the old marks.
    private mutating func replaceStatements(from start: Int, with fresh: [Range<Int>], meeting met: StatementMark?, at next: Int, delta: Int) {
        let first = Self.partition(statements, from: 0) { $0.lowerBound >= start }
        guard let met else {
            statements.replaceSubrange(first..<statements.count, with: fresh)
            return
        }
        // Inside a statement, that statement goes on: it is the first one from its start on.
        let boundary = marks[next].statement?.lowerBound ?? marks[next].position
        let last = Self.partition(statements, from: first) { $0.lowerBound >= boundary }
        // It keeps its end, unless only blanks follow the place the readings met at.
        var goesOn: Range<Int>?
        if let text = met.statement, last < statements.count {
            let end = statements[last].upperBound
            goesOn = text.lowerBound..<(end > marks[next].position ? end + delta : text.upperBound)
        }
        statements.replaceSubrange(first..<last, with: fresh)
        let rest = first + fresh.count
        if delta != 0 {
            for index in rest..<statements.count {
                let range = statements[index]
                statements[index] = (range.lowerBound + delta)..<(range.upperBound + delta)
            }
        }
        if let goesOn { statements[rest] = goesOn }
    }

    private mutating func replaceMarks(_ range: Range<Int>, with fresh: [StatementMark], meeting met: StatementMark?, delta: Int) {
        let meeting = met == nil || range.upperBound >= marks.count ? 0 : marks[range.upperBound].position
        marks.replaceSubrange(range, with: fresh)
        var index = range.lowerBound + fresh.count
        // The statement the readings met in: its start is what it is now, and so is its end as far as it was read there.
        if let text = met?.statement {
            while index < marks.count, let old = marks[index].statement {
                let end = old.upperBound > meeting ? old.upperBound + delta : text.upperBound
                marks[index].statement = text.lowerBound..<end
                marks[index].position += delta
                index += 1
            }
        }
        guard delta != 0 else { return }
        for index in index..<marks.count {
            marks[index].position += delta
            marks[index].statement = marks[index].statement.map { (old: Range<Int>) -> Range<Int> in (old.lowerBound + delta)..<(old.upperBound + delta) }
        }
    }

    /// The index of the first element from `start` on that meets `predicate`, which every one after it meets too.
    private static func partition<Element>(_ elements: [Element], from start: Int, where predicate: (Element) -> Bool) -> Int {
        partition(elements, min(start, elements.count)..<elements.count, where: predicate)
    }

    /// The same within `range` of the elements; its end when none does.
    private static func partition<Element>(_ elements: [Element], _ range: Range<Int>, where predicate: (Element) -> Bool) -> Int {
        var low = range.lowerBound
        var high = range.upperBound
        while low < high {
            let middle = (low + high) / 2
            if predicate(elements[middle]) { high = middle } else { low = middle + 1 }
        }
        return low
    }
}

private extension SQLToken {
    func moved(by delta: Int) -> SQLToken {
        SQLToken(kind: kind, range: Range(uncheckedBounds: (range.lowerBound + delta, range.upperBound + delta)))
    }
}
