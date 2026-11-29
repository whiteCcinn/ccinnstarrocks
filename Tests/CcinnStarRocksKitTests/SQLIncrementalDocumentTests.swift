import Foundation
import Testing
@testable import CcinnStarRocksKit

/// The incremental document is at any time what the lexer and the splitter find in the whole text.
@Suite("SQL incremental document", .serialized)
struct SQLIncrementalDocumentTests {
    // MARK: Cases

    /// Edits whose effect reaches beyond what they touch.
    @Test func editsThatChangeTheirSurroundings() {
        Self.check("SELECT 'a', 'b', 'c'; SELECT 2", [(8, 1, ""), (8, 0, "'"), (12, 1, "\""), (0, 0, "'"), (0, 1, "")])
        Self.check("a /* b */ c; d /* e */ f", [(2, 1, ""), (2, 0, "/"), (7, 2, ""), (7, 0, "*/"), (3, 0, "!"), (3, 0, "/"), (24, 0, " /*")])
        Self.check("a -- b; c\n d; e", [(4, 1, ""), (4, 0, " "), (3, 1, ""), (3, 0, "-"), (9, 1, ""), (2, 0, "'")])
        Self.check("a --\rb; c", [(4, 1, "x"), (4, 1, "\r"), (3, 1, ""), (3, 0, "-"), (4, 1, "\r\n"), (4, 1, "")])
        Self.check("a --", [(4, 0, "x"), (4, 1, ""), (4, 0, "\n"), (3, 0, " ")])
        Self.check("a - b", [(3, 0, "-"), (3, 1, ""), (2, 0, "-"), (3, 1, ""), (2, 1, "/"), (3, 0, "*"), (2, 1, "")])
        // What stands before a dot decides whether `.5` is a number; a keyword does not make it a member.
        Self.check("1e+5 1e+x .5 t.5 `t`.5 t.5e+3", [(3, 1, "x"), (3, 1, "5"), (2, 1, ""), (13, 1, ")"), (13, 1, "t"), (19, 1, ""), (23, 0, "1")])
        Self.check("in.5e1 t.5e1 ..5", [(1, 1, "x"), (1, 1, "n"), (7, 1, "1"), (7, 1, "t"), (13, 0, " "), (13, 1, ""), (12, 0, "a")])
        Self.check("1.e+5x 1.5e-3 1.end 0x1F .5x", [(1, 1, ""), (1, 0, "."), (4, 1, "x"), (4, 1, "5"), (3, 1, ""), (3, 0, "-"), (2, 1, "")])
        Self.check("a.b.c.1e5 .5 a .5", [(2, 1, ""), (1, 1, ""), (1, 0, "."), (10, 0, "x"), (15, 1, "")])
        Self.check("a<=>b a->b a!=b a|||||b", [(3, 0, " "), (2, 1, ""), (8, 0, "="), (9, 0, "|"), (18, 1, ""), (18, 0, "&&")])
        Self.check("@a @@b @`c d` @", [(1, 0, "@"), (7, 1, ""), (8, 0, "`"), (15, 0, "x"), (2, 0, ".5")])
        // Characters the server drops separate tokens, and hide nothing.
        Self.check("SELECT 1;# no comment; \\ 2;\u{7F}3\u{0}; 'a\\'b' 'c'", [(9, 1, ""), (9, 0, "#"), (24, 1, ""), (24, 0, "\\"), (28, 0, "#"), (33, 1, "x")])
        Self.check("SELECT 1;\r\nSELECT '\u{1F600}';\r\n名 = 2 \u{1F600} 3", [(19, 2, "ab"), (19, 1, "c"), (9, 1, ""), (9, 0, "\r"), (21, 0, "é")])
        Self.check("$$a;b$$ ; $$ c", [(0, 1, ""), (0, 0, "$"), (3, 0, "'"), (3, 1, ""), (12, 0, "$$")])
    }

    /// Comments before a statement's text do not belong to it, those within and behind it do.
    @Test func commentsAroundStatements() {
        Self.check("-- a\nSELECT 1 /* b */ -- c\n; /* d */ ; e", [(0, 5, ""), (0, 0, "x "), (0, 2, "/* y */"), (9, 1, " "), (7, 8, ""), (0, 7, "")])
        Self.check("a -- b   \n  ;  c /* d   ", [(2, 0, "-"), (2, 1, ""), (9, 0, "e"), (10, 1, ""), (24, 0, " */ "), (25, 1, "")])
        Self.check("a /* b", [(6, 0, "  "), (6, 2, " */  "), (2, 1, ""), (2, 0, "/"), (0, 1, "")])
        Self.check("a -- b", [(2, 2, ""), (2, 0, "--"), (6, 0, "  "), (0, 2, ""), (0, 0, "x;")])
        Self.check(";;; a ;;; b", [(0, 1, ""), (2, 0, "c"), (6, 1, ""), (3, 0, "'"), (3, 1, ""), (0, 0, "-- ")])
    }

    /// A statement long enough to be read from its middle, with blanks and comments around.
    @Test func longStatements() {
        let values = String(repeating: "(1, 'x;y', \"z\"), -- ;\n", count: 400)
        let script = "SELECT 1;\n  /* note; */ INSERT INTO t VALUES " + values + "(2)" + String(repeating: " ", count: 3_000) + "; SELECT 2"
        let length = script.utf16.count
        Self.check(script, [(20, 0, "x"), (5_000, 0, "x"), (5_000, 1, ";"), (5_000, 1, "x"), (12, 0, "SELECT 0; "), (12, 10, ""),
                            (length - 1_500, 0, "y"), (length - 1_500, 1, ""), (length - 3_000, 0, "y"), (length - 2_000, 900, ""), (30, 0, "'"), (30, 1, ""),
                            (length - 900, 0, "-- "), (length - 900, 3, ""), (20, 30, "")])
        // Nothing but comments for a long time: no statement starts there, until text does.
        Self.check(String(repeating: "-- D\n", count: 1_000) + "a; b//", [(100, 0, "D"), (2_000, 5, ""), (2_500, 0, "\nx\n"), (2_500, 3, ""), (4_990, 0, "x")])
        Self.check("a" + String(repeating: " ", count: 5_000) + "; b", [(5_000, 0, "/* c */"), (5_000, 7, ""), (0, 1, ""), (0, 0, "a"), (2_000, 1, "x"), (2_000, 1, " "), (3_000, 1, ";")])
    }

    @Test func rangesOutsideTheTextAreRefused() {
        var document = SQLIncrementalDocument("SELECT 1")
        let before = document.tokens
        for range in [0..<9, Int.max..<Int.max, -1..<2] {
            let applied = document.replace(range, with: [])
            #expect(!applied, "\(range)")
        }
        #expect(document.tokens == before)
        #expect(document.length == 8)
    }

    /// What is known ends with a number that the text behind it, not read yet, can make longer.
    @Test func anEditBehindWhatIsRead() {
        var document = SQLIncrementalDocument(units: Array("1.e+x y".utf16), reading: 0)
        #expect(document.readLength == 2)
        document.replace(4..<5, with: Array("5".utf16), reading: 0)
        #expect(Self.problems(with: document, "made longer").isEmpty)
        document.replace(4..<5, with: Array("x".utf16), reading: 0)
        #expect(Self.problems(with: document, "made shorter").isEmpty)
    }

    @Test func anEmptyDocument() {
        Self.check("", [(0, 0, "SELECT 1; SELECT 2"), (0, 18, ""), (0, 0, ";"), (0, 1, "-- x")])
    }

    // MARK: Fuzzing

    static let pieces: [String] = [
        "SELECT", "in", "a", "b.c", "t.", ".5", ".5x", "1", "1.", "1.5", "1e", "1e+", "1e5", "1.5e-3", "1.end", "0x1F", "x'41", "'", "''", "'a'", "'a''b'",
        "'a\\'b'", "\\", "\\N", "\"", "\"q\"", "\"\"", "`", "`n`", "``", "@", "@@", "@a", "@a.b", "@`x y`", "--", "-- ", "-- c\n", "-- c\r", "-", "#", "# c\n",
        "/*", "*/", "/* c */", "/*! x */", "/*+ SET_VAR(a=1) */", "/*/", "/", "*", "/**/", "<", "=", "<=>", "->", "!=", "||", "&&", ":=", "[", "]", "{", "}", ":",
        ";", ";;", "; ", ",", "(", ")", "f(", " ", "  ", "\t", "\n", "\r\n", "\r", "\n\n", "\u{0}", "\u{0B}", "\u{7F}", "\u{A0}", "名", "é", "e\u{301}", "\u{1F600}",
        "ﬁ", "ı", "$", "$$", "$$ x; y $$", "DELIMITER //\n", "BEGIN SELECT 1; END", "INSERT INTO t VALUES (1, 'x');\n", "SELECT a.id FROM orders a WHERE a.x = 'y';\n",
    ]

    @Test func randomEditsKeepTheDocumentExact() async {
        let problems = await onDedicatedThread { () -> [String] in
            var problems: [String] = []
            for round in 0..<240 {
                var generator = SeededRandom(seed: UInt64(round) &* 7_919 &+ 13)
                problems += Self.fuzz(edits: 60, startPieces: Int.random(in: 0...60, using: &generator), &generator)
            }
            return problems
        }
        #expect(problems.isEmpty, "\(problems.prefix(3))")
    }

    /// Many small edits in one long script, where reading must start and stop inside it.
    @Test(arguments: [4_242, 4_243, 4_244, 4_245] as [UInt64])
    func randomEditsInALongScript(seed: UInt64) async {
        let problems = await onDedicatedThread { () -> [String] in
            var generator = SeededRandom(seed: seed)
            return Self.fuzz(edits: 250, startPieces: 2_500, &generator)
        }
        #expect(problems.isEmpty, "\(problems.prefix(3))")
    }

    /// Letters typed one by one, as the editor does, and deleted again.
    @Test func typingAScriptKeyByKey() async {
        let problems = await onDedicatedThread { () -> [String] in
            let script = "SELECT 'a;b' AS \"c\", `d` FROM t -- x;\nWHERE a = 1.5e-3 /* y; */ AND b.5 = .5;\r\nSELECT /*+ SET_VAR(a=1) */ {'k': [1]} # 2;\nSELECT @`v`"
            var problems: [String] = []
            var document = SQLIncrementalDocument("SELECT 0; SELECT 9;\n")
            var position = 9
            for unit in script.utf16 {
                document.replace(position..<position, with: [unit])
                position += 1
                problems += Self.problems(with: document, "typed up to \(position)")
            }
            while position > 9 {
                position -= 1
                document.replace(position..<(position + 1), with: [])
                problems += Self.problems(with: document, "deleted down to \(position)")
            }
            return problems
        }
        #expect(problems.isEmpty, "\(problems.prefix(3))")
    }

    /// Half of a character above U+FFFF, which an edit can leave behind.
    @Test func loneSurrogates() {
        var document = SQLIncrementalDocument("SELECT '\u{1F600}'; a \u{1F600} b; c")
        for (range, replacement) in [(8..<9, []), (8..<9, [0x61]), (13..<14, []), (13..<14, [0x27]), (13..<14, [0xDC00, 0xD83D])] as [(Range<Int>, [UInt16])] {
            let applied = document.replace(range, with: replacement)
            #expect(applied, "\(range)")
            #expect(Self.problems(with: document, "after \(range)").isEmpty)
        }
    }

    // MARK: Time

    /// Whatever the length of the script, a key is read with its surroundings only.
    @Test func anEditReadsItsSurroundings() {
        let line = "SELECT a.id, b.name FROM orders a JOIN customers b ON a.id = b.id WHERE a.x = 'y';\n"
        var document = SQLIncrementalDocument(String(repeating: line, count: 3_000))
        for position in [3, document.length / 2, document.length] {
            document.replace(position..<position, with: [0x61])
            #expect(document.lastRead.count < 30, "\(position): \(document.lastRead)")
            #expect(document.isRead)
        }
    }

    /// A quote that opens a string changes everything behind it: that is read in portions, and the quote that closes it
    /// makes the rest known again at once.
    @Test func whatChangesUpToTheEndIsReadInPortions() {
        let line = "SELECT a.id, 'it' FROM orders a;\n"
        var document = SQLIncrementalDocument(String(repeating: line, count: 3_000))
        let whole = document.tokens
        document.replace(7..<7, with: [0x27], reading: 500)
        #expect(!document.isRead)
        #expect(document.readLength < 1_500)
        #expect(document.tokens == SQLLexer(units: document.units).tokens())
        document.replace(8..<8, with: [0x27], reading: 500)
        #expect(document.isRead)
        document.replace(7..<9, with: [], reading: 500)
        #expect(document.isRead)
        #expect(document.tokens == whole)

        document.replace(7..<7, with: [0x27], reading: 500)
        let visible = document.tokenIndices(in: 5_000..<5_100)
        #expect(!visible.isEmpty)
        #expect(document.readLength >= 5_100 && !document.isRead)
        while !document.isRead { document.readOn(10_000) }
        #expect(document.token(at: document.tokens.count) == nil)
    }

    // MARK: Checks

    /// Applies `edits` (offset, length, replacement) one after the other.
    static func check(_ text: String, _ edits: [(Int, Int, String)], sourceLocation: SourceLocation = #_sourceLocation) {
        var document = SQLIncrementalDocument(text)
        var problems: [String] = Self.problems(with: document, "at the start")
        for edit in edits {
            let range = edit.0..<(edit.0 + edit.1)
            let applied = document.replace(range, with: Array(edit.2.utf16))
            #expect(applied, "\(edit) does not fit", sourceLocation: sourceLocation)
            problems += Self.problems(with: document, "after \(edit)")
        }
        #expect(problems.isEmpty, "\(problems.prefix(2))", sourceLocation: sourceLocation)
    }

    static func fuzz(edits: Int, startPieces: Int, _ generator: inout SeededRandom) -> [String] {
        var text: String = ""
        for _ in 0..<startPieces { text += pieces.randomElement(using: &generator) ?? "" }
        var document = SQLIncrementalDocument(text)
        var expected = Array(text.utf16)
        var problems: [String] = Self.problems(with: document, "at the start")
        for _ in 0..<edits where problems.isEmpty {
            let start = Int.random(in: 0...expected.count, using: &generator)
            let isLarge = Int.random(in: 0..<12, using: &generator) == 0
            let removed = min(expected.count - start, Int.random(in: 0...(isLarge ? 200 : 4), using: &generator))
            var inserted: String = ""
            for _ in 0..<Int.random(in: 0...(isLarge ? 12 : 2), using: &generator) { inserted += pieces.randomElement(using: &generator) ?? "" }
            let units = Array(inserted.utf16)
            let portion: Int = [0, 1, 20, 300, Int.max].randomElement(using: &generator) ?? 0
            expected.replaceSubrange(start..<(start + removed), with: units)
            document.replace(start..<(start + removed), with: units, reading: portion)
            switch Int.random(in: 0..<6, using: &generator) {
            case 0: document.readOn(Int.random(in: 0...200, using: &generator))
            case 1:
                let lower = Int.random(in: 0...expected.count, using: &generator)
                let upper = min(expected.count, lower + Int.random(in: 0...100, using: &generator))
                let found = document.tokenIndices(in: lower..<upper).compactMap { document.token(at: $0) }
                let overlapping = SQLLexer(units: expected).tokens().filter { $0.range.upperBound > lower && $0.range.lowerBound < upper }
                if found != overlapping { problems.append("tokens in \(lower)..<\(upper) after \(start), \(removed), \(inserted.debugDescription)") }
            default: break
            }
            if document.units != expected { problems.append("units differ after \(start), \(removed), \(inserted.debugDescription)") }
            problems += Self.problems(with: document, "after \(start), \(removed), \(inserted.debugDescription)")
        }
        return problems
    }

    /// What differs from the whole text's tokens and statements.
    static func problems(with document: SQLIncrementalDocument, _ when: String) -> [String] {
        let text = String(decoding: document.units, as: UTF16.self)
        let lexer = SQLLexer(units: document.units)
        var problems: [String] = []
        let tokens = lexer.tokens()
        if document.tokens != tokens { problems.append("tokens \(when): \(text.prefix(300).debugDescription)") }
        // What is known already is exact, too.
        var known = 0
        while let token = document.token(at: known) {
            if known >= tokens.count || tokens[known] != token { problems.append("token \(known) \(when): \(text.prefix(300).debugDescription)") }
            known += 1
        }
        let first = tokens.firstIndex { $0.range.upperBound > document.readLength } ?? tokens.count
        if known != first { problems.append("\(known) tokens known up to \(document.readLength), not \(first) \(when)") }
        let statements = SQLStatementSplitter.split(lexer: lexer, tokens: tokens).map(\.range)
        if document.statements != statements {
            problems.append("statements \(when): \(document.statements) not \(statements): \(text.prefix(300).debugDescription)")
        }
        return problems
    }
}

/// SplitMix64: the same edits on every run.
struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}
