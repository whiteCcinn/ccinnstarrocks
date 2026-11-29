import Foundation
import Testing
@testable import CcinnStarRocksKit

/// What the outline finds in a statement, finished or not: blocks, sources, outputs, common tables.
@Suite("SQL outline")
struct SQLOutlineTests {
    @Test func selectLists() {
        Self.check("""
        SELECT a, t.b, shop.t.c AS x, d y, COUNT(*) n, a + 1, 'x' AS 'label', `odd name`, t.*, lake.web.t.*, * FROM t
          select t -> a, t.b, shop.t.c:x, d:y, agg:n, expr, expr:label, odd name, t.*, lake.web.t.*, *
        SELECT DISTINCT a FROM t
          select t -> a
        SELECT * EXCLUDE (a, b), t.* EXCEPT (c) FROM t
          select t -> *, t.*
        SELECT SUM(a) OVER (PARTITION BY b) s, ROUND(SUM(a), 2) r, MAX(b), LENGTH(c) FROM t
          select t -> expr:s, agg:r, agg, expr
        SELECT SUM(a) FILTER (WHERE b = 1) s FROM t
          select t -> agg:s
        SELECT CASE WHEN a = 1 THEN b ELSE c END AS d, IF(a, b, c) e, a IS NULL f FROM t
          select t -> expr:d, expr:e, expr:f
        SELECT (SELECT COUNT(*) FROM u) n, a FROM t
          select t -> expr:n, a
          select sub(0) u -> agg
        SELECT DATE '2024-01-01' d, INTERVAL 1 DAY + a i FROM t
          select t -> expr:d, expr:i
        SELECT status, date, user, rank, name AS order_name FROM t
          select t -> status, date, user, rank, name:order_name
        SELECT a AS rank, b AS date FROM t
          select t -> a:rank, b:date
        SELECT 1
          select -> expr
        SELECT @a, @@session.sql_mode AS m
          select -> expr, expr:m
        """)
    }

    @Test func arraysMapsAndStructs() {
        Self.check("""
        SELECT [1, 2] a, b[1], b[1].c d, MAP{'x': 1} m, ARRAY<INT>[1, 2] e, {d '2024-01-01'} f FROM t
          select t -> expr:a, expr, expr:d, expr:m, expr:e, expr:f
        SELECT array_map(x -> x + 1, a) b, array_map((x, y) -> x + y, a, c) FROM t
          select t -> expr:b, expr
        SELECT CAST(a AS ARRAY<STRUCT<b INT, c MAP<STRING, INT>>>) x, d FROM t
          select t -> expr:x, d
        SELECT a[(SELECT MAX(b) FROM u)] FROM t
          select t -> expr
          select sub(0) u -> agg
        """)
    }

    @Test func tablesAndAliases() {
        Self.check("""
        SELECT * FROM orders
          select orders -> *
        SELECT * FROM orders o
          select orders o -> *
        SELECT * FROM shop.orders AS `o o`
          select shop.orders o o -> *
        SELECT * FROM lake.web.events e, 2024_report r
          select lake.web.events e, 2024_report r -> *
        SELECT * FROM `shop`.`order items` oi, customers
          select shop.order items oi, customers -> *
        SELECT * FROM status s, date, user user
          select status s, date, user user -> *
        SELECT * FROM a JOIN b ON a.id = b.id LEFT JOIN c USING (id) WHERE a.x = 1
          select a, +b, +c -> *
        SELECT * FROM a CROSS JOIN c RIGHT OUTER JOIN e ON 1 = 1 LEFT SEMI JOIN f ON e.x = f.x RIGHT ANTI JOIN g ON g.x = e.x
          select a, +c, +e, +f, +g -> *
        SELECT * FROM a NULL AWARE LEFT ANTI JOIN b ON a.x = b.x
          select a, +b -> *
        SELECT * FROM a ASOF JOIN b x ON a.k = x.k AND a.t >= x.t WHERE a.k = 1
          select a, +b x -> *
        SELECT * FROM a o ASOF LEFT JOIN b ON o.k = b.k
          select a o, +b -> *
        SELECT * FROM a JOIN [BROADCAST] b x ON a.id = x.id LEFT JOIN [shuffle] c USING (id)
          select a, +b x, +c -> *
        SELECT * FROM (a JOIN b ON a.id = b.id) JOIN c ON c.id = b.id
          select a, +b, +c -> *
        SELECT * FROM ((a JOIN b x ON a.id = x.id) JOIN (c, d) ON c.id = a.id)
          select a, +b x, +c, d -> *
        SELECT * FROM t PARTITION (p0, p1) AS x WHERE 1
          select t x -> *
        SELECT * FROM t PARTITION (p0) TABLET (10001) WHERE 1
          select t -> *
        SELECT * FROM t [_META_] x
          select t x -> *
        SELECT * FROM t FOR VERSION AS OF 12 AS x JOIN u FOR TIMESTAMP AS OF '2024-01-01 00:00:00' ON 1 WHERE 1
          select t x, +u -> *
        SELECT * FROM t PIVOT (SUM(a) FOR b IN (1, 2)) p JOIN u ON u.x = p.x
          select t p, +u -> *
        SELECT 1 FROM DUAL WHERE 1
          select -> expr
        SELECT * FROM orders o ORDER BY o.id DESC NULLS LAST LIMIT 10 OFFSET 5
          select orders o -> *
        """)
    }

    /// An alias that is also how a clause starts is the clause.
    @Test func wordsThatAreNamesUnlessAClauseFollows() {
        Self.check("""
        SELECT a FROM t QUALIFY ROW_NUMBER() OVER (ORDER BY b) = 1
          select t -> a
        SELECT a FROM t x QUALIFY a = 1 ORDER BY a
          select t x -> a
        SELECT status, qualify, pivot FROM t
          select t -> status, qualify, pivot
        SELECT t.qualify, t.asof FROM t
          select t -> t.qualify, t.asof
        """)
    }

    @Test func callsWithFromAreNotFromClauses() {
        Self.check("""
        SELECT EXTRACT(YEAR FROM created_at) y FROM orders
          select orders -> expr:y
        """)
    }

    @Test func derivedTables() {
        Self.check("""
        SELECT d.id FROM (SELECT order_id AS id, city FROM orders) d
          select (1) d -> d.id
          select derived(0) orders -> order_id:id, city
        SELECT * FROM (SELECT a FROM t) AS d (x, y) JOIN u ON u.x = d.x
          select (1) d[x,y], +u -> *
          select derived(0) t -> a
        SELECT * FROM t, LATERAL (SELECT * FROM u WHERE u.id = t.id) l
          select t, (1) l -> *
          select lateral(0) u -> *
        SELECT * FROM (SELECT a FROM t UNION ALL SELECT b FROM u ORDER BY 1) d
          select (1) d -> *
          select derived(0) t -> a
          select branch(1)<0 u -> b
        SELECT * FROM ((SELECT a FROM t) UNION (SELECT b FROM u)) d, v
          select (1) d, v -> *
          select derived(0) t -> a
          select branch(1)<0 u -> b
        SELECT * FROM ((SELECT a FROM t) d JOIN u ON u.a = d.a)
          select (1) d, +u -> *
          select derived(0) t -> a
        SELECT * FROM (VALUES (1, 2), (3, 4)) AS v (a, b)
          select (1) v[a,b] -> *
          select derived(0) -> expr:column_0, expr:column_1
        SELECT * FROM (WITH c AS (SELECT 1 a) SELECT a FROM c) d
          select (1) d -> *
          select derived(0) c -> a with c=2
          select cte(1) -> expr:a
        """)
    }

    @Test func tableFunctions() {
        Self.check("""
        SELECT * FROM TABLE(generate_series(1, 10)) AS g (n) WHERE n > 1
          select generate_series(generate_series) g[n] -> *
        SELECT * FROM t, unnest(t.tags) AS u (tag) WHERE tag = 1
          select t, unnest(unnest) u[tag] -> *
        SELECT * FROM t CROSS JOIN LATERAL unnest(t.a, t.b) u (x, y)
          select t, +unnest(unnest) u[x,y] -> *
        SELECT * FROM t LEFT JOIN unnest(t.a) AS u ON TRUE WHERE 1
          select t, +unnest(unnest) u -> *
        INSERT INTO t SELECT a FROM FILES('path' = 's3://x', 'format' = 'parquet') f
          insert t
          select derived(0) FILES() f -> a
        """)
    }

    @Test func subqueries() {
        Self.check("""
        SELECT a FROM t WHERE id IN (SELECT id FROM u) AND EXISTS (SELECT 1 FROM v WHERE v.id = t.id)
          select t -> a
          select sub(0) u -> id
          select sub(0) v -> expr
        SELECT a FROM t WHERE (b, c) IN (SELECT b, c FROM u WHERE u.d = (SELECT MAX(d) FROM v))
          select t -> a
          select sub(0) u -> b, c
          select sub(1) v -> agg
        SELECT a FROM t JOIN u ON u.id = (SELECT MIN(id) FROM w) ORDER BY (SELECT 1)
          select t, +u -> a
          select sub(0) w -> agg
          select sub(0) -> expr
        SELECT COALESCE((SELECT x FROM u LIMIT 1), 0) c FROM t GROUP BY a HAVING COUNT(*) > (SELECT 1 FROM v)
          select t -> expr:c
          select sub(0) u -> x
          select sub(0) v -> expr
        SELECT ((SELECT a FROM t) UNION (SELECT b FROM u)) x FROM w
          select w -> expr:x
          select sub(0) t -> a
          select branch(1)<0 u -> b
        """)
    }

    @Test func setOperations() {
        Self.check("""
        SELECT a FROM t1 UNION SELECT b FROM t2 UNION ALL SELECT c FROM t3 ORDER BY a LIMIT 1
          select t1 -> a
          select branch(0) t2 -> b
          select branch(0) t3 -> c
        (SELECT a FROM t1) UNION DISTINCT (SELECT b FROM t2) ORDER BY a
          select t1 -> a
          select branch(0) t2 -> b
        SELECT a FROM t1 EXCEPT SELECT b FROM t2 INTERSECT SELECT c FROM t3 MINUS SELECT d FROM t4
          select t1 -> a
          select branch(0) t2 -> b
          select branch(0) t3 -> c
          select branch(0) t4 -> d
        ((SELECT a FROM t1))
          select t1 -> a
        SELECT a FROM t1 UNION (SELECT b FROM t2 UNION SELECT c FROM t3)
          select t1 -> a
          select branch(0) t2 -> b
          select branch(1) t3 -> c
        """)
    }

    @Test func commonTables() {
        Self.check("""
        WITH recent AS (SELECT id FROM orders), top (a, b) AS (SELECT id, 1 FROM recent) SELECT a FROM top t
          select top t -> a with recent=1, top[a,b]=2
          select cte(0) orders -> id
          select cte(0) recent -> id, expr
        WITH RECURSIVE r (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM r WHERE n < 5) SELECT * FROM r
          select r -> * with r[n]=1 recursive
          select cte(0) -> expr
          select branch(1)<0 r -> expr
        WITH c AS (SELECT 1 x) UPDATE t SET y = c.x FROM c WHERE t.x = c.x
          update t, c with c=1
          select cte(0) -> expr:x
        WITH c AS (SELECT 1 x) DELETE FROM t WHERE x IN (SELECT x FROM c)
          delete t with c=1
          select cte(0) -> expr:x
          select sub(0) c -> x
        INSERT INTO t (a) WITH c AS (SELECT 1 x) SELECT x FROM c
          insert t cols(a)
          select derived(0) c -> x with c=2
          select cte(1) -> expr:x
        SELECT * FROM t WHERE id IN (WITH c AS (SELECT 1 x) SELECT x FROM c)
          select t -> *
          select sub(0) c -> x with c=2
          select cte(1) -> expr:x
        WITH a AS (SELECT 1 x), b
          other with a=1, b
          select cte(0) -> expr:x
        WITH a AS (SELECT 1 x), b AS (
          other with a=1, b
          select cte(0) -> expr:x
        """)
    }

    @Test func inserts() {
        Self.check("""
        INSERT INTO t (a, `b`, c) VALUES (1, 2, (SELECT MAX(c) FROM u))
          insert t cols(a,b,c)
          select sub(0) u -> agg
        INSERT INTO lake.web.t PARTITION (dt = '2024-01-01') SELECT a FROM u
          insert lake.web.t
          select derived(0) u -> a
        INSERT OVERWRITE shop.t PARTITION (p0, p1) WITH LABEL load_1 (a) SELECT a FROM u WHERE a > 1
          insert shop.t cols(a)
          select derived(0) u -> a
        INSERT INTO t BY NAME SELECT * FROM a JOIN b ON a.x = b.x
          insert t
          select derived(0) a, +b -> *
        INSERT INTO t WITH LABEL l PROPERTIES ('strict_mode' = 'true') VALUES (1)
          insert t
        INSERT INTO t (SELECT a FROM u)
          insert t
          select derived(0) u -> a
        INSERT INTO t (a, b) (SELECT a FROM u) UNION SELECT b FROM v
          insert t cols(a,b)
          select derived(0) u -> a
          select branch(1)<0 v -> b
        INSERT INTO FILES('path' = 's3://x', 'format' = 'parquet') SELECT a FROM u
          insert
          select derived(0) u -> a
        """)
    }

    @Test func updatesAndDeletes() {
        Self.check("""
        UPDATE orders SET a = 1 WHERE id = 2
          update orders
        UPDATE shop.orders SET a = c.b, c = (SELECT 1 FROM x) FROM customers c JOIN d ON d.id = c.id WHERE orders.id = c.id
          update shop.orders, customers c, +d
          select sub(0) x -> expr
        DELETE FROM orders WHERE id = 1
          delete orders
        DELETE FROM orders PARTITION (p0) WHERE id IN (SELECT id FROM x)
          delete orders
          select sub(0) x -> id
        DELETE FROM orders USING customers c JOIN d ON d.id = c.id WHERE orders.id = c.id
          delete orders, customers c, +d
        """)
    }

    @Test func statementsAroundQueries() {
        Self.check("""
        EXPLAIN SELECT a FROM t
          select t -> a
        EXPLAIN ANALYZE SELECT a FROM t
          select t -> a
        EXPLAIN COSTS INSERT INTO t SELECT a FROM u
          insert t
          select derived(0) u -> a
        EXPLAIN VERBOSE UPDATE t SET a = 1
          update t
        TRACE TIMES OPTIMIZER SELECT a FROM t
          select t -> a
        CREATE TABLE a AS SELECT x, y FROM b
          ddl
          select derived(0) b -> x, y
        CREATE TABLE IF NOT EXISTS a (id, n) PRIMARY KEY (id) DISTRIBUTED BY HASH (id) BUCKETS 4 PROPERTIES ('replication_num' = '1') AS SELECT x, y FROM b
          ddl
          select derived(0) b -> x, y
        CREATE OR REPLACE VIEW v (p COMMENT 'x', q) COMMENT 'y' SECURITY INVOKER AS SELECT x, y FROM b
          ddl
          select derived(0) b -> x, y
        CREATE MATERIALIZED VIEW m PARTITION BY date_trunc('day', dt) DISTRIBUTED BY HASH (a) REFRESH ASYNC START ('2024-01-01') EVERY (INTERVAL 1 DAY) PROPERTIES ('a' = 'b') AS SELECT a, dt FROM t
          ddl
          select derived(0) t -> a, dt
        ALTER VIEW v AS SELECT x FROM b
          ddl v
          select derived(0) b -> x
        SUBMIT TASK t1 SCHEDULE EVERY (INTERVAL 1 DAY) AS INSERT OVERWRITE a SELECT x FROM b
          insert a
          select derived(0) b -> x
        CREATE PIPE p PROPERTIES ('a' = 'b') AS INSERT INTO a SELECT x FROM FILES('path' = 'x')
          ddl
          insert a
          select derived(1) FILES() -> x
        PREPARE p FROM SELECT a FROM t
          select t -> a
        ALTER TABLE lake.web.t ADD COLUMN x INT AFTER y
          ddl lake.web.t
        CREATE INDEX i ON t (a) USING BITMAP
          ddl t
        CREATE ROUTINE LOAD shop.j ON orders COLUMNS (a, b = c + 1), WHERE a > 1 PROPERTIES ('x' = 'y') FROM KAFKA ('k' = 'v')
          ddl orders
        LOAD LABEL shop.l (DATA INFILE ('x') INTO TABLE t COLUMNS TERMINATED BY ',' (a, b)) WITH BROKER
          other t cols(a,b)
        """)
    }

    @Test func otherClauses() {
        Self.check("""
        SELECT a FROM t GROUP BY GROUPING SETS ((a, b), (a), ()) HAVING COUNT(*) > 1 ORDER BY a ASC, b DESC LIMIT 1, 2
          select t -> a
        SELECT a FROM t GROUP BY ROLLUP (a, b) ORDER BY ALL
          select t -> a
        SELECT GROUP_CONCAT(DISTINCT a ORDER BY b DESC SEPARATOR ',') g, ARRAY_AGG(a ORDER BY b NULLS LAST) h FROM t
          select t -> agg:g, agg:h
        SELECT LAG(a IGNORE NULLS) OVER (ORDER BY b), LAG(a) IGNORE NULLS OVER (ORDER BY b) l FROM t
          select t -> expr, expr:l
        SELECT a FROM t INTO OUTFILE 's3://x' FORMAT AS CSV PROPERTIES ('a' = 'b')
          select t -> a
        """)
    }

    /// The cursor is usually in the middle: whatever is written after the gap still counts.
    @Test func unfinishedStatements() {
        Self.check("""
        SELECT FROM a
          select a ->
        SELECT a, FROM t
          select t -> a
        SELECT o. FROM orders o
          select orders o ->
        SELECT a, o.
        FROM orders o
          select orders o -> a
        SELECT * FROM a JOIN WHERE x = 1
          select a -> *
        SELECT * FROM a LEFT JOIN b ON WHERE x = 1 GROUP BY y
          select a, +b -> *
        SELECT * FROM a JOIN b ON a. JOIN c ON c.id = a.id
          select a, +b, +c -> *
        SELECT * FROM a JOIN [BROAD JOIN c ON c.id = a.id
          select a, +c -> *
        SELECT * FROM a LEFT WHERE 1
          select a -> *
        SELECT a FROM t WHERE id IN ( GROUP BY a ORDER BY b
          select t -> a
        SELECT a FROM t WHERE id IN (SELECT id FROM u WHERE ORDER BY a
          select t -> a
          select sub(0) u -> id
        SELECT COUNT( FROM t
          select t -> agg
        SELECT COUNT(a, MAX(b FROM t JOIN u ON u.id = IF(t.a WHERE 1
          select t, +u -> agg
        SELECT (a + b FROM t
          select t -> expr
        SELECT [a, b FROM t
          select t -> expr
        SELECT MAP{'a': b FROM t
          select t -> expr
        SELECT a[ FROM t JOIN u ON u.x[ = 1 WHERE
          select t, +u -> expr
        SELECT CASE WHEN a THEN FROM t
          select t -> expr
        SELECT CASE WHEN a = 1 FROM t WHERE x = CASE
          select t -> expr
        SELECT a FROM t WHERE x = AND y = 1 ORDER BY
          select t -> a
        SELECT a FROM t WHERE x BETWEEN 1 GROUP BY a
          select t -> a
        SELECT * FROM (SELECT * FROM t WHERE id IN ( ORDER BY x) d JOIN u
          select (1) d, +u -> *
          select derived(0) t -> *
        SELECT * FROM ( WHERE 1
          select (?) -> *
        SELECT * FROM () d
          select (?) d -> *
        SELECT * FROM a, WHERE 1
          select a -> *
        SELECT * FROM a x y z WHERE 1
          select a x -> *
        SELECT a FROM t UNION
          select t -> a
        SELECT a FROM t UNION SELECT
          select t -> a
          select branch(0) ->
        SELECT SUM(a) OVER (PARTITION BY FROM t
          select t -> expr
        SELECT a FROM t WHERE a = 1) AND b = 2
          select t -> a
        UPDATE t SET a = WHERE id = 1
          update t
        UPDATE SET a = 1
          update
        DELETE FROM WHERE id = 1
          delete
        INSERT INTO SELECT a FROM u
          insert
          select derived(0) u -> a
        INSERT INTO t (a, VALUES (1, 2)
          insert t cols(a)
        INSERT INTO t ( SELECT a FROM u
          insert t
          select derived(0) u -> a
        CREATE TABLE t PROPERTIES ( AS SELECT a FROM u
          ddl
          select derived(0) u -> a
        SELECT a b, c FROM t WHERE ORDER BY a,
          select t -> a:b, c
        """)
    }

    @Test func aMissingNameOrOperator() {
        Self.check("""
        SELECT a FROM t WHERE IN (SELECT id FROM u) AND b = (SELECT MAX(q) FROM w)
          select t -> a
          select sub(0) u -> id
          select sub(0) w -> agg
        SELECT a FROM t WHERE x (SELECT 1 FROM u) y LIKE 'x' GROUP BY z
          select t -> a
          select sub(0) u -> expr
        SELECT a FROM t JOIN u ON t.x u.y LEFT JOIN v ON v.z = 1 WHERE LIKE 'x' OR b
          select t, +u, +v -> a
        SELECT a b c.d, e FROM t x y, u
          select t x, u -> a:b, c.d, e
        WITH AS (SELECT a FROM t), s AS (SELECT b FROM u) SELECT * FROM s
          select s -> * with s=2
          select cte(0) t -> a
          select cte(0) u -> b
        WITH r ( AS (SELECT a FROM t), s (SELECT b FROM u) SELECT * FROM s
          select s -> * with r[]=1, s=2
          select cte(0) t -> a
          select cte(0) u -> b
        UPDATE t SET c = 1 x FROM u JOIN v ON u.a v.b WHERE d IN (SELECT e FROM w)
          update t, u, +v
          select sub(0) w -> e
        """)
    }

    private static let gappedQueries: [String] = [
        "SELECT o.id, c.name AS n, COUNT(*) FROM orders o JOIN customers c ON o.customer_id = c.id LEFT JOIN items i ON i.order_id = o.id "
            + "AND i.kind = 1 WHERE o.status = 'x' AND c.city IN (1, 2) GROUP BY o.id, c.name HAVING COUNT(*) > 1 ORDER BY n DESC LIMIT 5",
        "SELECT a FROM t WHERE id IN (SELECT id FROM u WHERE x = 1 AND y IN (SELECT z FROM v)) AND b = (SELECT MAX(q) FROM w) ORDER BY a",
        "SELECT d.x, e.y FROM (SELECT a AS x FROM t WHERE b = 1) d JOIN (SELECT c AS y FROM u) e ON d.x = e.y WHERE d.x > 1",
        "WITH r AS (SELECT a FROM t), s AS (SELECT b FROM u) SELECT r.a, s.b FROM r JOIN s ON r.a = s.b WHERE r.a > 1",
        "SELECT CASE WHEN a = 1 THEN b ELSE c END AS d, SUM(e) OVER (PARTITION BY f ORDER BY g) h FROM t x JOIN v AS y ON x.a = y.b",
        "UPDATE orders SET a = c.b, d = 1 FROM customers c JOIN v ON c.id = v.cid WHERE c.id = orders.cid AND x IN (SELECT y FROM z)",
        "INSERT INTO t (a, b) SELECT c, d FROM u JOIN v ON u.x = v.y WHERE u.z = 1",
        "SELECT IF(a = 1, (SELECT b FROM t2), c) FROM t1 JOIN t3 ON k WHERE EXISTS (SELECT 1 FROM t4 WHERE t4.a = t1.a)",
    ]

    /// Whatever single token is still to be written, the tables written before and after it are there.
    @Test(arguments: gappedQueries)
    func aGapKeepsTheOtherTables(query: String) {
        let introducing: Set<String> = ["SELECT", "FROM", "JOIN", "UPDATE", "INSERT", "INTO", "WITH", "("]
        let lexer = SQLLexer(query)
        let all = Self.tables(of: query)
        for token in lexer.tokens() where !introducing.contains(lexer.text(of: token)) {
            let gap = NSRange(location: token.range.lowerBound, length: token.range.count)
            let spaces = String(repeating: " ", count: token.range.count)
            let unfinished = (query as NSString).replacingCharacters(in: gap, with: spaces)
            let found = Self.tables(of: unfinished)
            let expected = all.filter { !$0.overlaps(token.range) }
            #expect(expected.allSatisfy(found.contains), "\(unfinished)")
        }
    }

    /// Where the tables of a statement are named.
    private static func tables(of text: String) -> [Range<Int>] {
        var ranges: [Range<Int>] = []
        for block in outline(of: text).blocks {
            for source in block.sources {
                guard case let .table(path) = source.kind else { continue }
                let length: Int = path.joined(separator: ".").utf16.count
                ranges.append(source.range.lowerBound..<(source.range.lowerBound + length))
            }
        }
        return ranges
    }

    /// Two statements without a `;` between them: the second is a block of its own, seeing nothing of the first.
    @Test func aMissingSemicolon() {
        Self.check("""
        SELECT * FROM a x SELECT b FROM c
          select a x -> *
          select c -> b
        SELECT SELECT b FROM c
          select ->
          select c -> b
        UPDATE t SET a = 1 SELECT b FROM c
          update t
          select c -> b
        SELECT * FROM t WHERE id IN (SELECT id FROM u SELECT b FROM c
          select t -> *
          select sub(0) u -> id
          select c -> b
        """)
    }

    @Test func hintsAndUnknownTextDoNotBreakTheOutline() {
        Self.check("""
        SELECT /*+ SET_VAR(query_timeout = 10) */ a FROM /* x */ t WHERE ? = :name AND {d '2024-01-01'} < b ORDER BY a
          select t -> a
        SELECT a \\ b ? ?? FROM t ]] JOIN u ~ WHERE
          select t, +u -> a:b
        """)
    }

    @Test func rangesCoverTheBlocks() throws {
        let text = "SELECT a FROM t1 WHERE id IN (SELECT id FROM t2 x) UNION SELECT b FROM (SELECT 1) d"
        let outline = Self.outline(of: text)
        let pieces = outline.blocks.map { (text as NSString).substring(with: NSRange(location: $0.range.lowerBound, length: $0.range.count)) }
        #expect(pieces == [text, "SELECT id FROM t2 x", "SELECT b FROM (SELECT 1) d", "SELECT 1"])
        let source = try #require(outline.blocks[1].sources.first)
        #expect((text as NSString).substring(with: NSRange(location: source.range.lowerBound, length: source.range.count)) == "t2 x")
        let output = try #require(outline.blocks[2].outputs.first)
        #expect((text as NSString).substring(with: NSRange(location: output.range.lowerBound, length: output.range.count)) == "b")
    }

    @Test func aCommonTableEndsAfterItsBody() throws {
        let text = "WITH a AS (SELECT 1), b (x) AS (SELECT 2) SELECT 3"
        let tables = Self.outline(of: text).blocks[0].commonTables
        let pieces = tables.map { (text as NSString).substring(with: NSRange(location: $0.range.lowerBound, length: $0.range.count)) }
        #expect(pieces == ["a AS (SELECT 1)", "b (x) AS (SELECT 2)"])
    }

    @Test func columnsACreateTableDefines() {
        let outline = Self.outline(of: "CREATE TABLE t (id BIGINT NOT NULL, `full name` VARCHAR(20) DEFAULT 'x', tags ARRAY<STRUCT<a INT, b STRING>>, "
            + "n BIGINT SUM, INDEX i (status) USING BITMAP, status STRING) PRIMARY KEY (id)")
        #expect(outline.blocks[0].definedColumns == ["id", "full name", "tags", "n", "status"])
    }

    /// Clauses before the query name its outputs: `DISTRIBUTED BY HASH (|`.
    @Test func columnsAMaterializedViewDefines() {
        let outline = Self.outline(of: "CREATE MATERIALIZED VIEW m DISTRIBUTED BY HASH (day) AS SELECT date(a) AS day, b, SUM(c) FROM t")
        #expect(outline.blocks[0].definedColumns == ["day", "b"])
    }

    // MARK: Sketches

    /// Cases as text: a statement in lines without indentation, then one indented line per block it must have.
    static func check(_ table: String, sourceLocation: SourceLocation = #_sourceLocation) {
        var statement = ""
        var expected: [String] = []
        func verify() {
            guard !statement.isEmpty else { return }
            let found = sketch(of: outline(of: statement))
            #expect(found == expected, "\(statement)", sourceLocation: sourceLocation)
        }
        for line in table.components(separatedBy: "\n") {
            if line.hasPrefix("  ") {
                expected.append(line.trimmingCharacters(in: .whitespaces))
            } else if expected.isEmpty {
                statement += statement.isEmpty ? line : "\n" + line
            } else {
                verify()
                statement = line
                expected = []
            }
        }
        verify()
    }

    static func outline(of text: String) -> SQLOutline {
        let lexer = SQLLexer(text)
        return SQLOutline.parse(tokens: significantTokens(of: lexer), lexer: lexer)
    }

    static func significantTokens(of lexer: SQLLexer) -> [SQLToken] {
        lexer.tokens().filter { $0.kind != .comment }
    }

    /// One line per block: `verb nesting sources -> outputs with common tables …`.
    static func sketch(of outline: SQLOutline) -> [String] { outline.blocks.map { sketch(of: $0, in: outline) } }

    private static func sketch(of block: SQLOutline.Block, in outline: SQLOutline) -> String {
        var parts: [String] = [String(describing: block.verb)]
        switch block.nesting {
        case .statement: break
        case .subquery: parts[0] += " sub(\(block.parent ?? -1))"
        case .derivedTable: parts[0] += " derived(\(block.parent ?? -1))"
        case .lateral: parts[0] += " lateral(\(block.parent ?? -1))"
        case .commonTable: parts[0] += " cte(\(block.parent ?? -1))"
        case let .setOperationBranch(first):
            parts[0] += " branch(\(first))"
            if let parent = block.parent { parts[0] += "<\(parent)" }
        }
        if !block.sources.isEmpty { parts.append(block.sources.map(sketch(of:)).joined(separator: ", ")) }
        if !block.outputs.isEmpty || block.verb == .select {
            parts.append("->")
            if !block.outputs.isEmpty { parts.append(block.outputs.map(sketch(of:)).joined(separator: ", ")) }
        }
        if !block.commonTables.isEmpty {
            parts.append("with " + block.commonTables.map(sketch(of:)).joined(separator: ", "))
            if block.commonTables.contains(where: \.isRecursive) { parts.append("recursive") }
        }
        if let columns = block.insertColumns { parts.append("cols(\(columns.joined(separator: ",")))") }
        return parts.joined(separator: " ")
    }

    private static func sketch(of table: SQLOutline.CommonTable) -> String {
        let columns: String = table.columns.map { "[\($0.joined(separator: ","))]" } ?? ""
        let body: String = table.body.map { "=\($0)" } ?? ""
        return table.name + columns + body
    }

    private static func sketch(of source: SQLOutline.Source) -> String {
        var text = source.isJoined ? "+" : ""
        switch source.kind {
        case let .table(path): text += path.joined(separator: ".")
        case let .derived(block): text += "(\(block.map(String.init) ?? "?"))"
        case let .function(name, columns): text += "\(name)(\(columns.joined(separator: ",")))"
        }
        if let alias = source.alias { text += " \(alias)" }
        if let columns = source.columnAliases { text += "[\(columns.joined(separator: ","))]" }
        return text
    }

    private static func sketch(of output: SQLOutline.Output) -> String {
        var text: String
        switch output.value {
        case let .star(qualifier): text = (qualifier + ["*"]).joined(separator: ".")
        case let .column(path): text = path.joined(separator: ".")
        case let .expression(hasAggregate): text = hasAggregate ? "agg" : "expr"
        }
        if let alias = output.alias { text += ":\(alias)" }
        return text
    }
}
