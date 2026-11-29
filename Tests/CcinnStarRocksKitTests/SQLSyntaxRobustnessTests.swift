import Foundation
import Testing
@testable import CcinnStarRocksKit

/// The outline and the position take any tokens: they never trap, stay within bounds, and take linear time. Serialized, so
/// that the fuzzing does not slow what is timed.
@Suite("SQL syntax robustness", .serialized)
struct SQLSyntaxRobustnessTests {
    /// One statement of every kind the reader knows.
    static let corpus: [String] = """
    SELECT DISTINCT a, t.b AS x, COUNT(*) n, CASE WHEN a = 1 THEN 'x' ELSE (SELECT MAX(c) FROM u WHERE u.id = t.id) END FROM shop.t AS t LEFT JOIN u ON u.id = t.id AND u.k IN (1, 2) WHERE a BETWEEN 1 AND 2 OR NOT EXISTS (SELECT 1 FROM v) GROUP BY a, b HAVING COUNT(*) > 1 QUALIFY ROW_NUMBER() OVER (ORDER BY a) = 1 ORDER BY a DESC NULLS LAST LIMIT 5, 10
    WITH RECURSIVE r (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM r WHERE n < 5), s AS (SELECT * FROM (VALUES (1, 2)) v) SELECT * EXCLUDE (a) FROM r JOIN s USING (n)
    (SELECT a FROM t) UNION ALL (SELECT b FROM u) MINUS SELECT c FROM v ORDER BY a LIMIT 1 OFFSET 2
    SELECT SUM(a) OVER (PARTITION BY b ORDER BY c ROWS BETWEEN 1 PRECEDING AND CURRENT ROW) s, SUM(a) FILTER (WHERE b > 1), LAG(x) IGNORE NULLS OVER (ORDER BY y), GROUP_CONCAT(DISTINCT a ORDER BY b SEPARATOR ',') FROM (SELECT a FROM t) AS d (x, y), LATERAL unnest(d.x) l (z)
    SELECT EXTRACT(YEAR FROM d), CAST(a AS ARRAY<STRUCT<b INT, c STRING>>), CONVERT(b, VARCHAR(10)), d + INTERVAL 1 DAY, a->'$.x', [1, 2][1].c, MAP{'a': [1]}, ARRAY<INT>[1], {d '2024-01-01'}, array_map((x, y) -> x + y, e, f) FROM TABLE(generate_series(1, 2)) g (n)
    SELECT a FROM t PARTITION (p0) TABLET (1) x JOIN [BROADCAST] b FOR VERSION AS OF 3 AS c ON x.a = c.a LEFT SEMI JOIN d ON d.a = x.a ASOF JOIN e ON e.k = x.k AND e.t <= x.t GROUP BY GROUPING SETS ((a, b), ())
    SELECT * FROM (a JOIN b ON a.x = b.x) JOIN ((SELECT 1) UNION (SELECT 2)) c PIVOT (SUM(x) AS s FOR y IN ('a' AS a, 'b')) p WHERE c MATCH_ANY 'x y' INTO OUTFILE 's3://x' FORMAT AS CSV PROPERTIES ('a' = 'b')
    INSERT INTO shop.t PARTITION (p) WITH LABEL l (a, b) VALUES (1, DEFAULT), (2, 'x')
    INSERT OVERWRITE lake.web.t BY NAME WITH c AS (SELECT 1) SELECT * FROM c JOIN d ON c.x = d.x
    INSERT INTO FILES('path' = 's3://x') SELECT * FROM FILES('path' = 's3://y')
    UPDATE shop.t SET a = IF(u.b, 1, NULL), c = DEFAULT FROM u JOIN v USING (id) WHERE t.d LIKE 'a%'
    DELETE FROM t PARTITION (p) USING a JOIN b ON a.x = b.x WHERE a.id = t.id AND t.x IS NOT NULL
    EXPLAIN COSTS SELECT * FROM t WHERE a REGEXP '[0-9]' AND b MATCH 'x'
    CREATE TABLE IF NOT EXISTS shop.t (id BIGINT NOT NULL AUTO_INCREMENT COMMENT 'c', n VARCHAR(10) DEFAULT 'x', g INT AS (id + 1), tags ARRAY<INT>, k BIGINT SUM DEFAULT '0', INDEX i (n) USING BITMAP COMMENT 'x') ENGINE = OLAP PRIMARY KEY (id) COMMENT 'x' PARTITION BY RANGE (id) (PARTITION p0 VALUES LESS THAN ('10'), PARTITION p1 VALUES [('10'), ('20')), START ('1') END ('2') EVERY (INTERVAL 1 DAY)) DISTRIBUTED BY HASH (id) BUCKETS 4 ORDER BY (n) PROPERTIES ('replication_num' = '1') AS SELECT * FROM q
    CREATE OR REPLACE VIEW v (x COMMENT 'y') COMMENT 'z' SECURITY INVOKER AS SELECT a FROM t
    CREATE MATERIALIZED VIEW m REFRESH DEFERRED ASYNC START ('2024-01-01') EVERY (INTERVAL 1 DAY) PARTITION BY date_trunc('day', dt) DISTRIBUTED BY HASH (a) PROPERTIES ('a' = 'b') AS SELECT a, dt FROM t
    CREATE EXTERNAL CATALOG IF NOT EXISTS lake COMMENT 'x' PROPERTIES ('type' = 'iceberg', 'x' = 'y')
    CREATE ROUTINE LOAD shop.j ON t COLUMNS TERMINATED BY ',', COLUMNS (a, b = c + 1), WHERE a > 1 PROPERTIES ('x' = 'y') FROM KAFKA ('a' = 'b')
    CREATE INDEX i ON t (a) USING GIN ('parser' = 'english') COMMENT 'x'
    ALTER TABLE t ADD COLUMN a INT AFTER b, MODIFY COLUMN c STRING, DROP COLUMN d, RENAME COLUMN f TO g, ADD PARTITION p VALUES LESS THAN ('1'), SET ('x' = 'y'), SWAP WITH u, ORDER BY (a, b), ADD ROLLUP r (a)
    ALTER MATERIALIZED VIEW m REFRESH ASYNC EVERY (INTERVAL 1 DAY)
    DROP TABLE IF EXISTS shop.b FORCE
    DROP INDEX i ON t
    REFRESH MATERIALIZED VIEW m PARTITION START ('a') END ('b') FORCE WITH SYNC MODE
    SUBMIT TASK t SCHEDULE START ('x') EVERY (INTERVAL 1 DAY) PROPERTIES ('a' = 'b') AS INSERT OVERWRITE t SELECT * FROM u
    SHOW FULL COLUMNS FROM t FROM shop LIKE 'x%'
    SHOW PARTITIONS FROM t WHERE PartitionName LIKE 'a' ORDER BY x LIMIT 1
    SET SESSION TRANSACTION ISOLATION LEVEL READ COMMITTED
    SET CATALOG lake
    SET @a = (SELECT 1), GLOBAL x = ON
    GRANT SELECT, INSERT ON ALL TABLES IN DATABASE shop TO USER 'x'@'%' WITH GRANT OPTION
    LOAD LABEL shop.l (DATA INFILE ('f') NEGATIVE INTO TABLE t PARTITION (p) COLUMNS TERMINATED BY ',' FORMAT AS 'csv' (a, b) COLUMNS FROM PATH AS (c) SET (d = e + 1) WHERE a > 1) WITH BROKER 'b' ('x' = 'y') PROPERTIES ('a' = 'b')
    EXPORT TABLE t PARTITION (p) (a, b) TO 's3://x' PROPERTIES ('a' = 'b') WITH BROKER
    BACKUP SNAPSHOT shop.s TO r ON (t PARTITION (p), u) PROPERTIES ('a' = 'b')
    RESTORE SNAPSHOT shop.s FROM r ON (t AS u) PROPERTIES ('a' = 'b')
    ANALYZE FULL TABLE t (a, b) WITH SYNC MODE PROPERTIES ('x' = 'y')
    ANALYZE TABLE t UPDATE HISTOGRAM ON a, b WITH 10 BUCKETS
    ADMIN SET REPLICA STATUS PROPERTIES ('a' = 'b')
    CREATE FUNCTION f(INT, VARCHAR(3)) RETURNS INT PROPERTIES ('symbol' = 'x')
    """.components(separatedBy: "\n")

    // MARK: Fuzzing

    @Test func everyPrefixAndEveryCursor() async {
        let problems = await onDedicatedThread { () -> [String] in
            var problems: [String] = []
            for text in Self.corpus {
                let units = Array(text.utf16)
                for end in 0...units.count {
                    let prefix = String(decoding: units[..<end], as: UTF16.self)
                    problems += Self.problems(in: prefix, cursors: [end])
                }
                problems += Self.problems(in: text, cursors: Array(0...units.count))
            }
            return problems
        }
        #expect(problems.isEmpty, "\(problems.prefix(5))")
    }

    @Test func tokensDroppedRepeatedAndSwapped() async {
        let problems = await onDedicatedThread { () -> [String] in
            var generator = SeededGenerator(seed: 20_260_101)
            var problems: [String] = []
            for _ in 0..<1_000 {
                guard let text = Self.corpus.randomElement(using: &generator) else { continue }
                let lexer = SQLLexer(text)
                var pieces: [String] = lexer.tokens().map { lexer.text(of: $0) }
                for _ in 0..<Int.random(in: 1...6, using: &generator) where !pieces.isEmpty {
                    let place = Int.random(in: 0..<pieces.count, using: &generator)
                    switch Int.random(in: 0..<4, using: &generator) {
                    case 0: pieces.remove(at: place)
                    case 1: pieces.insert(pieces[place], at: Int.random(in: 0...pieces.count, using: &generator))
                    case 2: pieces.swapAt(place, Int.random(in: 0..<pieces.count, using: &generator))
                    default: pieces.removeSubrange(place..<min(pieces.count, place + 5))
                    }
                }
                let mangled = pieces.joined(separator: Bool.random(using: &generator) ? " " : "\n")
                problems += Self.problems(in: mangled, cursors: Self.someCursors(in: mangled, &generator))
            }
            return problems
        }
        #expect(problems.isEmpty, "\(problems.prefix(5))")
    }

    @Test func wordSoup() async {
        let problems = await onDedicatedThread { () -> [String] in
            var generator = SeededGenerator(seed: 7)
            var words: [String] = SQLKeywords.all.union(CompletionKeywords.reserved).sorted()
            for _ in 0..<20 { words += ["(", "(", ")", ",", ".", "=", "*", "?", ";", "{", "}", "[", "]", "<", ">"] }
            for _ in 0..<10 { words += ["a", "t", "`x y`", "'s'", "1", "1.5", "2024_x", "@v", "->", "||", "名", "ASOF", "PIVOT", "/*+ x */", "-- c\n"] }
            var problems: [String] = []
            for _ in 0..<1_000 {
                let count = Int.random(in: 0...40, using: &generator)
                let text: String = (0..<count).compactMap { _ in words.randomElement(using: &generator) }.joined(separator: " ")
                problems += Self.problems(in: text, cursors: Self.someCursors(in: text, &generator))
            }
            return problems
        }
        #expect(problems.isEmpty, "\(problems.prefix(5))")
    }

    @Test func randomBytes() async {
        let problems = await onDedicatedThread { () -> [String] in
            var generator = SeededGenerator(seed: 99)
            var problems: [String] = []
            for _ in 0..<1_000 {
                let count = Int.random(in: 0...60, using: &generator)
                let bytes: [UInt8] = (0..<count).map { _ in UInt8.random(in: 0...255, using: &generator) }
                let text = String(decoding: bytes, as: UTF8.self)
                problems += Self.problems(in: text, cursors: Self.someCursors(in: text, &generator))
            }
            return problems
        }
        #expect(problems.isEmpty, "\(problems.prefix(5))")
    }

    /// Tokens that are not the lexer's: whatever is passed, nothing is out of bounds.
    @Test func tokensOfAnotherText() {
        let long = SQLLexer(Self.corpus[0])
        let short = SQLLexer("SELECT")
        let outline = SQLOutline.parse(tokens: long.tokens(), lexer: short)
        let position = CompletionPosition.locate(tokens: long.tokens(), lexer: short, cursor: 300, outline: outline)
        #expect(outline.blocks.indices.contains(position.block))
        let empty = SQLOutline(blocks: [])
        #expect(CompletionPosition.locate(tokens: long.tokens(), lexer: long, cursor: 60, outline: empty).block == 0)
    }

    // MARK: Nesting

    /// On a thread with the 512 KB stack of a background thread.
    @Test(arguments: ["(", "[", "{", "a IN (", "(SELECT ", "SELECT * FROM (", "WITH x AS (", "f(", "CASE WHEN ", "NOT ", "EXISTS (SELECT 1 WHERE ",
                      "SELECT * FROM a JOIN (", "IF(a = (", "SUM(a) OVER (ORDER BY ", "VALUES (", "INSERT INTO t (SELECT ", "EXPLAIN ", "MAP{",
                      "ARRAY<", "CAST(a AS ARRAY<", "ARRAY<INT>[", "a[", "IN (", "AS (", "SELECT 1 UNION (", "WITH a AS (SELECT 1) ", "SUBMIT TASK AS ",
                      "CREATE PIPE p AS ", "PREPARE p FROM ", "TRACE TIMES ", "SUM(a) FILTER (WHERE ", "TABLE(", "JOIN [", "x -> "])
    func deepNesting(opening: String) async {
        let problems = await Self.onSmallStack { () -> [String] in
            var problems: [String] = []
            for prefix in ["", "SELECT * FROM t WHERE "] {
                let open = prefix + String(repeating: opening, count: opening.count < 3 ? 10_000 : 500)
                let closing = "1" + String(repeating: ")", count: 500) + " x"
                problems += Self.problems(in: open, cursors: [open.utf16.count / 2, open.utf16.count])
                problems += Self.problems(in: open + closing, cursors: [open.utf16.count + 250, open.utf16.count + 502])
            }
            return problems
        }
        #expect(problems.isEmpty, "\(problems.prefix(3).map { $0.prefix(200) })")
    }

    @Test func aPositionAfterDeepNestingIsStillFound() {
        let text = "SELECT * FROM t WHERE " + String(repeating: "(", count: 10_000) + "1" + String(repeating: ")", count: 10_000) + " "
        let position = CompletionPositionTests.locate(text, cursor: text.utf16.count)
        #expect(position.keywords.first == "AND")
    }

    // MARK: Time

    /// Statements that grow: n → text. Each is parsed, and located at its end and in its middle.
    @Test(arguments: GrowingStatement.allCases)
    func readingStaysLinear(statement: GrowingStatement) async {
        let growth = await measureGrowth(size: 100, factor: 8, make: { statement.text($0) }, run: { (text: String) -> Int in
            let located = Located(text)
            return located.outline.blocks.count + located.positionInMiddle().keywords.count + located.positionAtEnd().keywords.count
        })
        #expect(growth.isLinear, "\(statement): \(growth)")
    }

    @Test func locatingInLongListsStaysLinear() async {
        let inList = await measureGrowth(size: 5_000, factor: 4, make: { Located(GrowingStatement.inList.text($0)) }, run: { $0.positionAtEnd() })
        #expect(inList.isLinear, "\(inList)")
        let selectList = await measureGrowth(size: 2_000, factor: 4, make: { Located(GrowingStatement.selectList.text($0)) },
                                           run: { $0.positionInMiddle() })
        #expect(selectList.isLinear, "\(selectList)")
    }

    enum GrowingStatement: String, CaseIterable, Sendable {
        case inList, selectList, openSelectList, joins, conditions, unions, commonTables, openParentheses, openCalls, cases, subqueries
        case derivedTables, rows, assignments, insertColumns, createTable, alterTable, groupBy, parentheses, openPartition, dots, commas
        case missingSemicolons, garbage, strings, properties, grants, joinHints, parenthesizedJoins, arrays, openArrays, openTypes, lambdas, columnFilters

        func text(_ count: Int) -> String {
            func many(_ piece: String, _ separator: String = ", ") -> String {
                (0..<count).map { piece.replacingOccurrences(of: "#", with: String($0)) }.joined(separator: separator)
            }
            switch self {
            case .inList: return "SELECT * FROM t WHERE id IN (" + many("#") + ", "
            case .selectList: return "SELECT " + many("c#") + ", FROM t"
            case .openSelectList: return "SELECT " + many("f(c#, ", " ")
            case .joins: return "SELECT * FROM t " + many("LEFT JOIN u# a# ON a#.id = t.id AND a#.x IN (1)", " ")
            case .conditions: return "SELECT * FROM t WHERE " + many("a# = 1 AND b LIKE 'x'", " OR ")
            case .unions: return many("SELECT a# FROM t#", " UNION ALL ")
            case .commonTables: return "WITH " + many("c# AS (SELECT a FROM t#)") + " SELECT * FROM c1"
            case .openParentheses: return "SELECT * FROM t WHERE " + String(repeating: "(", count: count)
            case .openCalls: return "SELECT " + String(repeating: "f(", count: count)
            case .cases: return "SELECT " + many("CASE WHEN a# THEN b ELSE c END", " + ")
            case .subqueries: return "SELECT * FROM t WHERE " + many("a IN (SELECT b FROM u# WHERE c = #)", " AND ")
            case .derivedTables: return "SELECT * FROM " + many("(SELECT a FROM t#) d#")
            case .rows: return "INSERT INTO t (a, b) VALUES " + many("(#, 'x')")
            case .assignments: return "UPDATE t SET " + many("a# = IF(b, 1, NULL)")
            case .insertColumns: return "INSERT INTO t (" + many("c#") + ", "
            case .createTable: return "CREATE TABLE t (" + many("c# INT NOT NULL DEFAULT 1 COMMENT 'x'")
            case .alterTable: return "ALTER TABLE t " + many("ADD COLUMN c# INT AFTER b")
            case .groupBy: return "SELECT a FROM t GROUP BY " + many("c#") + ", "
            case .parentheses: return "SELECT " + many("((a#))", " + ")
            case .openPartition: return "SELECT " + String(repeating: "SUM(a) OVER (PARTITION BY ", count: count)
            case .dots: return "SELECT " + String(repeating: "a.", count: count)
            case .commas: return "SELECT a FROM t" + String(repeating: ",", count: count)
            case .missingSemicolons: return many("SELECT a FROM t#", "\n")
            case .garbage: return many("x ] = ) . , (", " ")
            case .strings: return "SELECT " + many("'x'", " ")
            case .properties: return "CREATE TABLE t (a INT) PROPERTIES (" + many("'a#' = 'b'")
            case .grants: return "GRANT " + many("SELECT")
            case .joinHints: return "SELECT * FROM t " + many("JOIN [BROADCAST] u# ON t.a = u#.a", " ")
            case .parenthesizedJoins: return "SELECT * FROM " + String(repeating: "(", count: count) + "a" + many(" JOIN b# ON 1)", "")
            case .arrays: return "SELECT " + many("[#, a[#].b]")
            case .openArrays: return "SELECT " + String(repeating: "[1, MAP{", count: count)
            case .openTypes: return "SELECT CAST(a AS " + String(repeating: "ARRAY<MAP<INT, ", count: count)
            case .lambdas: return "SELECT " + String(repeating: "array_map(x -> ", count: count)
            case .columnFilters: return "SELECT " + many("SUM(a#) FILTER (WHERE b = #)")
            }
        }
    }

    private struct Located: Sendable {
        let lexer: SQLLexer
        let tokens: [SQLToken]
        let outline: SQLOutline

        init(_ text: String) {
            lexer = SQLLexer(text)
            tokens = lexer.tokens()
            outline = SQLOutline.parse(tokens: tokens, lexer: lexer)
        }

        func positionAtEnd() -> CompletionPosition {
            CompletionPosition.locate(tokens: tokens, lexer: lexer, cursor: lexer.units.count, outline: outline)
        }

        func positionInMiddle() -> CompletionPosition {
            CompletionPosition.locate(tokens: tokens, lexer: lexer, cursor: tokens[tokens.count / 2].range.lowerBound, outline: outline)
        }
    }

    // MARK: Checks

    /// What is wrong with the outline of `text` and the positions at `cursors`.
    static func problems(in text: String, cursors: [Int]) -> [String] {
        let lexer = SQLLexer(text)
        let tokens = lexer.tokens()
        let outline = SQLOutline.parse(tokens: tokens, lexer: lexer)
        var problems: [String] = []
        let whole = 0..<(lexer.units.count + 1)
        func report(_ isFine: Bool, _ what: String) {
            if !isFine { problems.append("\(what): \(text)") }
        }
        report(!outline.blocks.isEmpty, "no block")
        report(outline.blocks.count <= tokens.count + 1, "\(outline.blocks.count) blocks for \(tokens.count) tokens")
        for (index, block) in outline.blocks.enumerated() {
            report(whole.contains(block.range.lowerBound) && whole.contains(block.range.upperBound), "range of block \(index)")
            report(block.parent.map { $0 < index } ?? true, "parent of block \(index)")
            if case let .setOperationBranch(first) = block.nesting { report(first < index, "first branch of block \(index)") }
            if let parent = block.parent, outline.blocks.indices.contains(parent) {
                report(outline.blocks[parent].range.lowerBound <= block.range.lowerBound, "block \(index) before its parent")
            }
            for source in block.sources {
                report(whole.contains(source.range.lowerBound) && whole.contains(source.range.upperBound), "range of a source")
                if case let .derived(body?) = source.kind { report(outline.blocks.indices.contains(body) && body > index, "derived block") }
                if case let .table(path) = source.kind { report(!path.isEmpty, "table without a name") }
            }
            for table in block.commonTables {
                report(table.body.map { outline.blocks.indices.contains($0) && $0 > index } ?? true, "body of a common table")
                report(whole.contains(table.range.lowerBound) && whole.contains(table.range.upperBound), "range of a common table")
            }
            for output in block.outputs {
                report(whole.contains(output.range.lowerBound) && whole.contains(output.range.upperBound), "range of an output")
            }
        }
        if outline.blocks.count < 60 {
            for (inner, outer) in strayNestings(in: outline) { report(false, "block \(inner) inside block \(outer), which does not enclose it") }
        }
        for cursor in cursors {
            let position = CompletionPosition.locate(tokens: tokens, lexer: lexer, cursor: cursor, outline: outline)
            report(outline.blocks.indices.contains(position.block), "block of the position at \(cursor)")
            report(position.keywords.count < 250 && Set(position.keywords).count == position.keywords.count, "keywords at \(cursor)")
            report(position.slot != .nothing || position.keywords.isEmpty, "keywords where nothing goes at \(cursor)")
        }
        return problems
    }

    /// Blocks that start inside another one that is none of their ancestors: its range has not been closed.
    private static func strayNestings(in outline: SQLOutline) -> [(inner: Int, outer: Int)] {
        var strays: [(inner: Int, outer: Int)] = []
        for (inner, block) in outline.blocks.enumerated() {
            var ancestors: Set<Int> = [0]
            var ancestor = block.parent
            while let current = ancestor, ancestors.insert(current).inserted { ancestor = outline.blocks[current].parent }
            for outer in 0..<inner where !ancestors.contains(outer) {
                let range = outline.blocks[outer].range
                if range.lowerBound < block.range.lowerBound, block.range.lowerBound < range.upperBound { strays.append((inner, outer)) }
            }
        }
        return strays
    }

    private static func someCursors(in text: String, _ generator: inout SeededGenerator) -> [Int] {
        (0..<4).map { _ in Int.random(in: 0...text.utf16.count, using: &generator) } + [text.utf16.count]
    }

    private static func onSmallStack<T: Sendable>(_ body: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { continuation in
            let thread = Thread { continuation.resume(returning: body()) }
            thread.stackSize = 512 << 10
            thread.start()
        }
    }
}

/// SplitMix64: the same inputs on every run.
private struct SeededGenerator: RandomNumberGenerator {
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
