import Foundation
import Testing
@testable import CcinnStarRocksKit

/// What may stand at a cursor: the slot, its block, and the keywords.
@Suite("Completion position")
struct CompletionPositionTests {
    // MARK: Expressions

    @Test func operandsAndWhatFollowsThem() {
        Self.check("""
        SELECT * FROM t WHERE | => operand(where) item ; ^NOT, EXISTS, CASE, -AND, -IN
        SELECT * FROM t WHERE a | => keywords ; ^IN, LIKE, IS NULL, BETWEEN, MATCH, AND, OR, GROUP BY, ORDER BY, LIMIT, -CASE, -XOR, -IS TRUE
        SELECT * FROM t WHERE a = | => operand(where) cmp=a eq ; ^NULL, TRUE, CASE, -ANY, -AND
        SELECT * FROM t WHERE a LIKE | => operand(where) cmp=a ; -ANY
        SELECT * FROM t WHERE a = 1 + | => operand(where)
        SELECT * FROM t WHERE a > now() - INTERVAL | => operand(where)
        SELECT * FROM t WHERE a = 1 | => keywords ; ^AND, OR, GROUP BY, ORDER BY, LIMIT, UNION ALL, QUALIFY, -CASE, -WHERE, -WINDOW
        SELECT * FROM t WHERE a = 1 AND | => operand(where) item
        SELECT * FROM t WHERE a = 1 OR b | => keywords ; ^IN
        SELECT * FROM t WHERE a = 1 && | => operand(where) item
        SELECT * FROM t WHERE o.status = | => operand(where) cmp=o.status eq
        SELECT * FROM t WHERE shop.o.status <> | => operand(where) cmp=shop.o.status eq
        SELECT * FROM t WHERE lake.web.e.id = | => operand(where) cmp=lake.web.e.id eq
        SELECT * FROM t WHERE `odd name` != | => operand(where) cmp=odd name eq
        SELECT * FROM t WHERE 2024_report = | => operand(where) cmp=2024_report eq
        SELECT * FROM t WHERE a <=> | => operand(where) cmp=a eq
        SELECT * FROM t WHERE a > | => operand(where) cmp=a
        SELECT * FROM t WHERE a + 1 = | => operand(where)
        SELECT * FROM t WHERE -a = | => operand(where)
        SELECT * FROM t WHERE LOWER(a) = | => operand(where)
        SELECT * FROM t WHERE 1 = | => operand(where)
        SELECT * FROM t WHERE a = b + | => operand(where)
        SELECT * FROM t WHERE NOT | => operand(where) item ; EXISTS
        SELECT * FROM t WHERE a NOT | => keywords ; ^IN, LIKE, BETWEEN, REGEXP, -AND
        SELECT * FROM t WHERE a IS | => keywords ; ^NULL, NOT NULL, -TRUE
        SELECT * FROM t WHERE a IS NOT | => keywords ; ^NULL, -TRUE
        SELECT * FROM t WHERE a IS NOT NULL | => keywords ; ^AND, OR, GROUP BY, -IN, -LIKE, -DIV
        SELECT * FROM t WHERE a IN (1, 2) | => keywords ; ^AND, -BETWEEN
        SELECT * FROM t WHERE a IS NULL AND b | => keywords ; ^IN
        SELECT * FROM t WHERE a IS NULL = | => operand(where)
        SELECT * FROM t WHERE a NOT LIKE | => operand(where) cmp=a
        SELECT * FROM t WHERE a LIKE 'x' | => keywords ; ^AND, -ESCAPE
        SELECT * FROM t WHERE a REGEXP | => operand(where) cmp=a
        SELECT * FROM t WHERE a MATCH_ANY | => operand(where) cmp=a
        SELECT * FROM t WHERE a MATCH 'x' | => keywords ; ^AND
        SELECT * FROM t WHERE a BETWEEN | => operand(where) cmp=a
        SELECT * FROM t WHERE a BETWEEN 1 | => keywords ; ^AND, -OR
        SELECT * FROM t WHERE a BETWEEN 1 AND | => operand(where) cmp=a
        SELECT * FROM t WHERE a BETWEEN 1 AND 2 | => keywords ; ^AND, OR, GROUP BY
        SELECT * FROM t WHERE a BETWEEN 1 AND 2 AND | => operand(where) item
        SELECT * FROM t WHERE (| => operand(where) item ; ^SELECT, WITH, NOT, -VALUES
        SELECT * FROM t WHERE (a = 1 | => keywords ; ^AND, OR, -GROUP BY
        SELECT * FROM t WHERE (a = 1 OR | => operand(where) item
        SELECT * FROM t WHERE (a = 1) | => keywords ; ^AND, GROUP BY
        SELECT * FROM t WHERE a = (| => operand(where) cmp=a eq ; ^SELECT
        SELECT * FROM t WHERE a = (SELECT 1) | => keywords ; ^AND
        SELECT * FROM t WHERE f(a) | => keywords ; ^IN
        SELECT * FROM t WHERE 'x' | => keywords ; IN
        SELECT * FROM t WHERE 1 | => keywords
        SELECT * FROM t WHERE NULL | => keywords
        SELECT * FROM t WHERE @x | => keywords
        SELECT * FROM t WHERE ? | => keywords
        SELECT * FROM t WHERE a->'$.x' = | => operand(where)
        SELECT * FROM t WHERE a = 1) AND | => operand(where) item
        SELECT * FROM t WHERE x = CURRENT_DATE | => keywords ; ^AND
        SELECT * FROM t WHERE d > DATE '2024-01-01' | => keywords ; ^AND
        SELECT * FROM t WHERE date | => keywords ; ^IN
        SELECT * FROM t WHERE status = | => operand(where) cmp=status eq
        """)
    }

    @Test func bracketsAndBraces() {
        Self.check("""
        SELECT [| => operand(select)
        SELECT [1, | => operand(select)
        SELECT [1, 2] | => keywords ; ^FROM, AS
        SELECT a[| => operand(select)
        SELECT a[1] | => keywords ; ^FROM, AS
        SELECT a[1] + | => operand(select)
        SELECT a[b + | => operand(select)
        SELECT a[1].| => nothing
        SELECT a[1].b | => keywords ; ^FROM, AS
        SELECT f(x).b | => keywords ; ^FROM, AS
        SELECT ARRAY<INT>[1, | => operand(select)
        SELECT MAP{'a': | => operand(select)
        SELECT MAP{'a': 1} | => keywords ; ^FROM, AS
        SELECT MAP<STRING, ARRAY<INT>>{'a': [1]} | => keywords ; ^FROM, AS
        SELECT [1, 2 FROM t WHERE | => operand(where) item
        SELECT * FROM t WHERE a[1] = | => operand(where)
        SELECT * FROM t WHERE array_contains([1, 2], | => operand(where) call=ARRAY_CONTAINS
        SELECT * FROM t WHERE a = [1] AND | => operand(where) item
        SELECT array_map(x -> | => operand(select) call=ARRAY_MAP
        SELECT array_map((x, y) -> x + | => operand(select) call=ARRAY_MAP
        SELECT {fn | => operand(select)
        SELECT {d '2024-01-01'} | => keywords ; ^FROM
        SELECT ] | => operand(select)
        """)
    }

    @Test func membership() {
        Self.check("""
        SELECT * FROM t WHERE a IN | => nothing
        SELECT * FROM t WHERE a IN (| => operand(where) cmp=a eq ; ^SELECT, WITH, -VALUES
        SELECT * FROM t WHERE o.a NOT IN (| => operand(where) cmp=o.a eq ; ^SELECT
        SELECT * FROM t WHERE a IN (1, | => operand(where) cmp=a eq ; -SELECT
        SELECT * FROM t WHERE a IN (1 | => keywords ; -GROUP BY
        SELECT * FROM t WHERE a IN (1, 2) | => keywords ; ^AND, GROUP BY
        SELECT * FROM t WHERE (a, b) IN (| => operand(where) ; ^SELECT
        SELECT * FROM t WHERE EXISTS | => nothing
        SELECT * FROM t WHERE EXISTS (| => keywords ; ^SELECT, WITH, -VALUES, -TABLE
        SELECT * FROM t WHERE NOT EXISTS (| => keywords ; ^SELECT
        SELECT * FROM t WHERE EXISTS (SELECT 1) | => keywords ; ^AND
        """)
    }

    @Test func caseExpressions() {
        Self.check("""
        SELECT CASE | => operand(select) ; ^WHEN
        SELECT CASE a | => keywords ; ^WHEN
        SELECT CASE WHEN | => operand(select) item ; ^NOT
        SELECT CASE WHEN a | => keywords ; ^IN, LIKE, AND, THEN, -FROM
        SELECT CASE WHEN a = | => operand(select) cmp=a eq
        SELECT CASE WHEN a = 1 | => keywords ; ^THEN, AND, OR
        SELECT CASE WHEN a THEN | => operand(select)
        SELECT CASE WHEN a THEN b | => keywords ; ^WHEN, ELSE, END
        SELECT CASE WHEN a THEN b ELSE | => operand(select)
        SELECT CASE WHEN a THEN b ELSE c | => keywords ; ^END
        SELECT CASE WHEN a THEN b END | => keywords ; ^FROM, AS
        SELECT CASE o.status WHEN | => operand(select) cmp=o.status eq
        SELECT CASE o.status WHEN 'x' THEN 1 WHEN | => operand(select) cmp=o.status eq
        SELECT CASE WHEN CASE WHEN a THEN b END = | => operand(select)
        SELECT * FROM t WHERE a = CASE WHEN x THEN 1 END | => keywords ; ^AND
        """)
    }

    @Test func calls() {
        Self.check("""
        SELECT COUNT(| => operand(select) call=COUNT ; ^DISTINCT
        SELECT COUNT(DISTINCT | => operand(select) call=COUNT ; -DISTINCT
        SELECT COUNT(* | => keywords ; -EXCLUDE
        SELECT IF(a, | => operand(select) call=IF
        SELECT IF(a = | => operand(select) cmp=a eq call=IF
        SELECT COALESCE(a, b) | => keywords ; ^FROM, AS
        SELECT ROUND(SUM(a), | => operand(select) call=ROUND
        SELECT shop.f(| => operand(select) call=F
        SELECT * FROM t WHERE DATE(| => operand(where) call=DATE
        SELECT CAST(| => operand(select) call=CAST
        SELECT CAST(a | => keywords ; ^AS
        SELECT CAST(a AS | => dataType ; ^BIGINT, STRING, LARGEINT, ARRAY, -SIGNED
        SELECT CAST(a AS VARCHAR(10)) | => keywords ; ^FROM
        SELECT CAST(a AS INT | => nothing
        SELECT CAST(a AS ARRAY<| => dataType ; BIGINT
        SELECT CAST(a AS MAP<INT, | => dataType ; BIGINT
        SELECT CAST(a AS ARRAY<INT>) | => keywords ; ^FROM
        SELECT CAST(a AS STRUCT<b INT, c ARRAY<STRING>>) | => keywords ; ^FROM
        SELECT CONVERT(a, | => dataType ; BIGINT
        SELECT EXTRACT(| => unit ; ^DAY, HOUR
        SELECT EXTRACT(YEAR | => keywords ; ^FROM
        SELECT EXTRACT(YEAR FROM | => operand(select) call=EXTRACT ; -NOT
        SELECT EXTRACT(YEAR FROM d | => keywords ; DIV, -FROM, -AND, -IN
        SELECT TRIM(| => operand(select) call=TRIM ; -BOTH
        SELECT TIMESTAMPDIFF(| => unit ; ^DAY
        SELECT TIMESTAMPDIFF(DAY, | => operand(select) call=TIMESTAMPDIFF
        SELECT DATE_ADD(a, INTERVAL 1 | => unit ; ^DAY, HOUR, QUARTER, -DAY_HOUR
        SELECT DATE_ADD(a, INTERVAL -1 | => unit
        SELECT DATE_ADD(a, INTERVAL 1 DAY | => keywords
        SELECT now() - INTERVAL 1 | => unit
        SELECT now() - INTERVAL 1 DAY | => keywords ; ^FROM
        SELECT GROUP_CONCAT(a | => keywords ; ^ORDER BY, SEPARATOR
        SELECT GROUP_CONCAT(a ORDER BY | => operand(select) item call=GROUP_CONCAT
        SELECT GROUP_CONCAT(a ORDER BY b | => keywords ; ^ASC, DESC, SEPARATOR, -LIMIT
        SELECT GROUP_CONCAT(a SEPARATOR | => nothing
        SELECT GROUP_CONCAT(a ORDER BY b SEPARATOR ',' | => nothing
        SELECT GROUP_CONCAT(a ORDER BY b SEPARATOR ',') | => keywords ; ^FROM
        SELECT ARRAY_AGG(a | => keywords ; ^ORDER BY, -SEPARATOR
        SELECT ARRAY_AGG(a ORDER BY b | => keywords ; ^ASC, -SEPARATOR
        SELECT LAG(a | => keywords ; ^IGNORE NULLS
        SELECT LAG(a IGNORE | => keywords ; ^NULLS
        SELECT ROW(| => operand(select) item
        """)
    }

    @Test func windows() {
        Self.check("""
        SELECT ROW_NUMBER() | => keywords ; ^OVER
        SELECT SUM(a) | => keywords ; ^FROM, OVER, FILTER
        SELECT SUM(a) FILTER | => nothing
        SELECT SUM(a) FILTER (| => keywords ; ^WHERE
        SELECT SUM(a) FILTER (WHERE | => operand(where) item
        SELECT SUM(a) FILTER (WHERE b = 1) | => keywords ; ^FROM, AS
        SELECT SUM(a) OVER | => nothing
        SELECT SUM(a) OVER (| => keywords ; ^PARTITION BY, ORDER BY, ROWS, -GROUPS
        SELECT SUM(a) OVER (PARTITION | => keywords ; ^BY
        SELECT SUM(a) OVER (PARTITION BY | => operand(window) item
        SELECT SUM(a) OVER (PARTITION BY a | => keywords ; ^ORDER BY, -FROM
        SELECT SUM(a) OVER (PARTITION BY a, | => operand(window) item listed=a
        SELECT SUM(a) OVER (PARTITION BY a ORDER BY | => operand(window) item
        SELECT SUM(a) OVER (ORDER BY a | => keywords ; ^ASC, DESC, NULLS FIRST, ROWS
        SELECT SUM(a) OVER (ORDER BY a DESC | => keywords ; ^NULLS FIRST, ROWS BETWEEN, -ASC
        SELECT SUM(a) OVER (ORDER BY a ROWS | => keywords ; ^BETWEEN, UNBOUNDED PRECEDING
        SELECT SUM(a) OVER (ORDER BY a ROWS BETWEEN | => keywords ; ^UNBOUNDED PRECEDING, CURRENT ROW
        SELECT SUM(a) OVER (ORDER BY a ROWS BETWEEN 1 | => keywords ; ^PRECEDING, FOLLOWING
        SELECT SUM(a) OVER (ORDER BY a ROWS BETWEEN UNBOUNDED PRECEDING | => keywords ; ^AND
        SELECT SUM(a) OVER (ORDER BY a ROWS BETWEEN UNBOUNDED PRECEDING AND | => keywords ; CURRENT ROW
        SELECT SUM(a) OVER (ORDER BY a ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW | => keywords ; none
        SELECT SUM(a) OVER (ORDER BY a) | => keywords ; ^FROM, AS
        SELECT LAG(a) IGNORE | => keywords ; ^NULLS
        SELECT LAG(a) IGNORE NULLS | => keywords ; ^OVER
        """)
    }

    // MARK: Queries

    @Test func selectLists() {
        Self.check("""
        SELECT | FROM a => operand(select) item ; ^DISTINCT, CASE
        SELECT DISTINCT | FROM a => operand(select) item ; -DISTINCT
        SELECT a | => keywords ; ^FROM, AS, -CASE
        SELECT a, | => operand(select) item listed=a ; -DISTINCT
        SELECT a, | , b, t.c, f(d) FROM t => operand(select) item listed=a,b,t.c
        SELECT a, cu|, b FROM t => operand(select) item listed=a,b
        SELECT * | => keywords ; ^FROM, EXCLUDE, -AS, -LIKE
        SELECT * EXCLUDE | => nothing
        SELECT * EXCLUDE (| => column.excluded
        SELECT * EXCLUDE (a, | => column.excluded[a]
        SELECT * EXCLUDE (a) | => keywords ; ^FROM, -EXCLUDE
        SELECT t.* | => keywords ; ^FROM
        SELECT a AS | => nothing
        SELECT a AS x | => keywords ; ^FROM, -AS
        SELECT a x | => keywords ; ^FROM, -AS
        SELECT 'a' | => keywords ; ^FROM, AS
        SELECT a + | => operand(select)
        SELECT (| => operand(select) item ; ^SELECT
        SELECT (SELECT | => operand(select) item @1
        SELECT (SELECT 1) | => keywords ; ^FROM, AS
        SELECT o.| FROM orders o => member(o).column
        SELECT shop.o.| => member(shop.o).column
        SELECT lake.web.o.| => member(lake.web.o).column
        SELECT o.na| FROM orders o => member(o).column
        SELECT a = | => operand(select) cmp=a eq
        SELECT a fr| => keywords ; ^FROM
        """)
    }

    @Test func sources() {
        Self.check("""
        SELECT * FROM | => table.from ; none
        SELECT * FROM a, | => table.from ; LATERAL
        SELECT * FROM a JOIN | => table.join
        SELECT * FROM a JOIN | WHERE x = 1 => table.join
        SELECT * FROM a o LEFT JOIN | => table.join
        SELECT * FROM a LEFT OUTER JOIN us| => table.join
        SELECT * FROM a LEFT SEMI JOIN | => table.join
        SELECT * FROM a RIGHT ANTI JOIN | => table.join
        SELECT * FROM a FULL OUTER JOIN | => table.join
        SELECT * FROM a ASOF JOIN | => table.join
        SELECT * FROM a NULL AWARE LEFT ANTI JOIN | => table.join
        SELECT * FROM a LEFT | => keywords ; ^JOIN, SEMI JOIN, ANTI JOIN, OUTER JOIN
        SELECT * FROM a o INNER | => keywords ; ^JOIN
        SELECT * FROM a JOIN [| => keywords ; ^BROADCAST, SHUFFLE, BUCKET, COLOCATE
        SELECT * FROM a JOIN [BROADCAST] | => table.join
        SELECT * FROM a JOIN [BROADCAST] b | => alias(b) ; ^ON, USING
        SELECT * FROM (| => table.from ; ^SELECT, WITH, VALUES
        SELECT * FROM (a JOIN | => table.join
        SELECT * FROM (a JOIN b | => alias(b) ; ^ON, USING
        SELECT * FROM (a JOIN b ON a.x = b.x) | => keywords ; ^WHERE, JOIN
        SELECT * FROM a | => alias(a) ; ^WHERE, JOIN, LEFT JOIN, LEFT SEMI JOIN, GROUP BY, ORDER BY, LIMIT, QUALIFY, AS, PARTITION, -FORCE INDEX, -WINDOW
        SELECT * FROM shop.a | => alias(shop.a)
        SELECT * FROM lake.web.a | => alias(lake.web.a)
        SELECT * FROM shop.| => member(shop).table.from
        SELECT * FROM lake.web.| => member(lake.web).table.from
        SELECT * FROM a JOIN shop.| => member(shop).table.join
        SELECT * FROM a AS | => alias(a) ; none
        SELECT * FROM a x | => keywords ; ^WHERE, JOIN, -AS
        SELECT * FROM a JOIN b | => alias(b) ; ^ON, USING, WHERE, AS
        SELECT * FROM a LEFT JOIN b | => alias(b) ; ^ON, USING, AS, -WHERE, -JOIN
        SELECT * FROM a LEFT SEMI JOIN b x | => keywords ; ^ON, USING, -WHERE
        SELECT * FROM a ASOF JOIN b x | => keywords ; ^ON, -WHERE
        SELECT * FROM a LEFT JOIN b ON a.x = b.x | => keywords ; WHERE, LEFT JOIN
        SELECT * FROM a LEFT JOIN b USING (x) | => keywords ; ^WHERE
        SELECT * FROM a JOIN b x | => keywords ; ^ON, USING, -AS
        SELECT * FROM a CROSS JOIN b x | => keywords ; ^WHERE, -ON
        SELECT * FROM (SELECT 1) | => keywords ; AS, WHERE
        SELECT * FROM (SELECT 1) AS | => nothing
        SELECT * FROM (SELECT 1) d | => keywords ; ^WHERE, JOIN
        SELECT * FROM a, LATERAL | => keywords ; ^UNNEST
        SELECT * FROM a, LATERAL (| => keywords ; ^SELECT
        SELECT * FROM a, LATERAL unnest(| => operand(from) call=UNNEST
        SELECT * FROM a, unnest(a.x) | => alias(unnest) ; AS, WHERE
        SELECT * FROM a, unnest(a.x) AS t (| => nothing
        SELECT * FROM TABLE | => nothing
        SELECT * FROM TABLE(| => operand(from)
        SELECT * FROM TABLE(generate_series(| => operand(from) call=GENERATE_SERIES
        SELECT * FROM TABLE(generate_series(1, 2)) | => keywords ; AS, WHERE
        SELECT * FROM a PARTITION (| => nothing
        SELECT * FROM a PARTITION (p) | => alias(a) ; ^WHERE, TABLET, -PARTITION, -FOR VERSION AS OF
        SELECT * FROM a FOR VERSION AS OF 3 | => alias(a) ; ^WHERE, PARTITION
        SELECT * FROM a TEMPORARY | => keywords ; ^PARTITION
        SELECT * FROM a TABLET (1) | => alias(a) ; ^WHERE
        SELECT * FROM a FOR | => keywords ; ^VERSION AS OF, TIMESTAMP AS OF
        SELECT * FROM a FOR VERSION AS OF | => operand(other)
        SELECT * FROM a FOR VERSION AS OF 1 x | => keywords ; ^WHERE
        SELECT * FROM a PIVOT | => nothing
        SELECT * FROM a [_META_] | => alias(a) ; ^WHERE
        SELECT * FROM 2024| => table.from
        SELECT * FROM 2024_re| => table.from
        """)
    }

    @Test func joinConditions() {
        Self.check("""
        SELECT * FROM a JOIN b ON | => join(on) item ; ^NOT
        SELECT * FROM a JOIN b ON | WHERE x = 1 => join(on) item
        SELECT * FROM a JOIN b ON (| => join(on) item ; ^SELECT
        SELECT * FROM a JOIN b ON a.x | => keywords ; ^IN
        SELECT * FROM a JOIN b ON a.x = | => operand(on) cmp=a.x eq
        SELECT * FROM a JOIN b ON a.x = b.x | => keywords ; ^AND, OR, JOIN, LEFT JOIN, WHERE, GROUP BY, ORDER BY
        SELECT * FROM a JOIN b ON a.x = b.x AND | => operand(on) item
        SELECT * FROM a JOIN b ON a.| => member(a).column
        SELECT * FROM a ASOF JOIN b ON | => join(on) item
        SELECT * FROM a LEFT JOIN unnest(a.x) AS u ON | => join(on) item
        SELECT * FROM a JOIN b USING | => nothing
        SELECT * FROM a JOIN b USING (| => column.using
        SELECT * FROM a JOIN b USING (x, | => column.using[x]
        SELECT * FROM a JOIN b USING (x) | => keywords ; ^WHERE
        """)
    }

    @Test func clauses() {
        Self.check("""
        SELECT a FROM t GROUP | => keywords ; ^BY
        SELECT a FROM t GROUP BY | => operand(groupBy) item ; ^ROLLUP, CUBE, GROUPING SETS
        SELECT a FROM t GROUP BY a | => keywords ; ^HAVING, ORDER BY, LIMIT, QUALIFY, -GROUP BY, -WITH ROLLUP
        SELECT a FROM t GROUP BY a, | => operand(groupBy) item listed=a ; -ROLLUP
        SELECT a FROM t GROUP BY a, |, t.b, DATE(c) ORDER BY x => operand(groupBy) item listed=a,t.b
        SELECT a FROM t GROUP BY ROLLUP (| => operand(groupBy) item
        SELECT a FROM t GROUP BY CUBE (a, | => operand(groupBy) item listed=a
        SELECT a FROM t GROUP BY GROUPING | => keywords ; ^SETS
        SELECT a FROM t GROUP BY GROUPING SETS | => nothing
        SELECT a FROM t GROUP BY GROUPING SETS ((| => operand(groupBy) item
        SELECT a FROM t GROUP BY GROUPING SETS ((a, b), (| => operand(groupBy) item
        SELECT a FROM t GROUP BY GROUPING SETS ((a), ()) | => keywords ; ^HAVING
        SELECT a FROM t GROUP BY DATE(| => operand(groupBy) call=DATE
        SELECT a FROM t HAVING | => operand(having) item
        SELECT a FROM t HAVING COUNT(*) > 1 | => keywords ; ^AND, OR, ORDER BY, QUALIFY
        SELECT a FROM t QUALIFY | => operand(qualify) item ; ^NOT
        SELECT a FROM t WHERE b = 1 QUALIFY ROW_NUMBER() | => keywords ; ^OVER
        SELECT a FROM t QUALIFY ROW_NUMBER() OVER (ORDER BY b) = 1 | => keywords ; ^AND, ORDER BY, LIMIT, -QUALIFY
        SELECT a FROM t ORDER | => keywords ; ^BY
        SELECT a FROM t ORDER BY | => operand(orderBy) item
        SELECT a FROM t ORDER BY a | => keywords ; ^ASC, DESC, NULLS LAST, LIMIT
        SELECT a FROM t ORDER BY a DESC | => keywords ; ^NULLS FIRST, LIMIT, -ASC, -DESC
        SELECT a FROM t ORDER BY a DESC NULLS | => keywords ; ^FIRST, LAST
        SELECT a FROM t ORDER BY a DESC NULLS LAST | => keywords ; ^LIMIT, -NULLS FIRST
        SELECT a FROM t ORDER BY a DESC, | => operand(orderBy) item listed=a
        SELECT a FROM t ORDER BY a, | , b DESC LIMIT 1 => operand(orderBy) item listed=a,b
        SELECT a FROM t LIMIT | => nothing
        SELECT a FROM t LIMIT 1 | => keywords ; ^OFFSET, -FOR UPDATE
        SELECT a FROM t LIMIT 1, | => nothing
        SELECT a FROM t LIMIT 1 OFFSET | => nothing
        SELECT a FROM t LIMIT 1 OFFSET 2 | => keywords ; -OFFSET
        SELECT a INTO | => keywords ; ^OUTFILE
        SELECT a FROM t INTO OUTFILE | => nothing
        SELECT a FROM t INTO OUTFILE 's3://x' | => keywords ; FORMAT AS, PROPERTIES
        SELECT a FROM t INTO OUTFILE 's3://x' FORMAT AS | => keywords ; ^CSV, PARQUET
        """)
    }

    @Test func setOperations() {
        Self.check("""
        SELECT a FROM t UNION | => keywords ; ^ALL, SELECT
        SELECT a FROM t UNION ALL | => keywords ; ^SELECT, -WITH
        SELECT * FROM t WHERE id IN (SELECT 1 FROM u | => alias(u) @1 ; WHERE, -INTO OUTFILE
        SELECT a FROM t MINUS | => keywords ; SELECT
        SELECT a FROM t1 UNION SELECT | FROM t2 => operand(select) item @1
        SELECT a FROM t1 UNION SELECT b FROM t2 WHERE | => operand(where) item @1
        SELECT a FROM t1 MINUS SELECT b FROM t2 WHERE | => operand(where) item @1
        SELECT a FROM t1 UNION SELECT b FROM t2 ORDER BY | => operand(orderBy) item result
        (SELECT a FROM t1) UNION (SELECT b FROM t2) ORDER BY | => operand(orderBy) item result
        (SELECT a FROM t1) UNION (SELECT b FROM t2 ORDER BY | => operand(orderBy) item @1
        (SELECT a FROM t1) | => keywords ; ^UNION ALL, UNION, ORDER BY
        (| => keywords ; ^SELECT
        SELECT * FROM (SELECT a FROM t1 UNION SELECT | FROM t2) d => operand(select) item @2
        SELECT * FROM t WHERE id IN (SELECT 1 EXCEPT | => keywords ; ^ALL, SELECT
        SELECT * FROM (VALUES | => nothing @1
        SELECT * FROM (VALUES (| => operand(values) @1
        SELECT * FROM (VALUES (1, 2)) | => keywords ; AS, WHERE
        """)
    }

    @Test func commonTables() {
        Self.check("""
        WITH | => keywords ; ^RECURSIVE
        WITH RECURSIVE | => nothing
        WITH r | => keywords ; ^AS
        WITH r (| => nothing
        WITH r (a) | => keywords ; ^AS
        WITH r AS | => nothing
        WITH r AS (| => keywords ; ^SELECT, WITH, -VALUES
        WITH r AS (SELECT | FROM t) SELECT 1 => operand(select) item @1
        WITH r AS (SELECT 1) | => keywords ; ^SELECT, UPDATE, DELETE FROM, -INSERT INTO
        WITH r AS (SELECT 1), | => nothing
        WITH r AS (SELECT 1) SELECT | FROM r => operand(select) item
        WITH r AS (SELECT 1) SELECT * FROM | => table.from
        WITH r AS (SELECT 1) UPDATE | => table.target
        """)
    }

    @Test func blocksAroundTheCursor() {
        Self.check("""
        SELECT a FROM t WHERE id IN (SELECT id FROM u WHERE | => operand(where) item @1
        SELECT a FROM t WHERE id IN (SELECT id FROM u WHERE |) AND b = 1 => operand(where) item @1
        SELECT a FROM t WHERE id IN (SELECT id FROM u) AND | => operand(where) item
        SELECT a FROM t WHERE id IN (| GROUP BY a => operand(where) cmp=id eq
        SELECT a FROM t WHERE id IN ( GROUP BY | => operand(groupBy) item
        SELECT (SELECT | FROM u) FROM t => operand(select) item @1
        SELECT |, (SELECT 1 FROM u) FROM t => operand(select) item
        SELECT * FROM (SELECT * FROM t WHERE |) d JOIN u => operand(where) item @1
        SELECT * FROM (SELECT * FROM t) d WHERE | => operand(where) item
        INSERT INTO t SELECT | FROM a => operand(select) item @1
        SELECT * FROM a SELECT | FROM b => operand(select) item @1
        SELECT SUM(a FROM t WHERE | => operand(where) item
        SELECT a FROM (SELECT city AS a FROM orders UNION SELECT name FROM customers) u WHERE | => operand(where) item
        SELECT a FROM (SELECT city AS a FROM orders UNION SELECT name FROM customers ORDER BY 1) u WHERE | => operand(where) item
        SELECT a FROM t WHERE b IN (SELECT 1 UNION ALL SELECT 2 EXCEPT SELECT 3) AND | => operand(where) item
        SELECT a FROM t WHERE b IN (SELECT 1 MINUS SELECT 2) AND | => operand(where) item
        SELECT a FROM ((SELECT 1) UNION SELECT 2) u WHERE | => operand(where) item
        SELECT a FROM ((SELECT 1) UNION (SELECT 2)) u WHERE | => operand(where) item
        WITH RECURSIVE r AS (SELECT id FROM customers UNION ALL SELECT id FROM orders) SELECT * FROM r WHERE | => operand(where) item
        WITH r AS (SELECT 1 UNION SELECT 2), s AS (SELECT | FROM t) SELECT 1 => operand(select) item @3
        CREATE MATERIALIZED VIEW v AS SELECT 1 UNION SELECT | FROM t => operand(select) item @2
        SUBMIT TASK AS INSERT INTO t SELECT | FROM u => operand(select) item @1
        """)
    }

    // MARK: Changes

    @Test func inserts() {
        Self.check("""
        INSERT | => keywords ; ^INTO, OVERWRITE
        INSERT INTO | => table.target
        INSERT OVERWRITE | => table.target
        INSERT INTO shop.| => member(shop).table.target
        INSERT INTO lake.web.| => member(lake.web).table.target
        INSERT INTO t | => keywords ; ^VALUES, SELECT, WITH, BY NAME, PARTITION, WITH LABEL, -SET
        INSERT INTO t BY | => keywords ; ^NAME
        INSERT INTO t WITH | => keywords ; ^LABEL
        INSERT INTO t WITH LABEL | => nothing
        INSERT INTO t WITH LABEL l | => keywords ; ^VALUES
        INSERT INTO t PARTITION (p) | => keywords ; ^VALUES, WITH LABEL, -PARTITION
        INSERT INTO t (| => column.insert ; ^SELECT
        INSERT INTO t (a, | => column.insert[a] ; none
        INSERT INTO t (a, |, b) VALUES (1) => column.insert[a,b]
        INSERT INTO t (a, b) | => keywords ; ^VALUES, SELECT, -BY NAME
        INSERT INTO t (a, b) VALUES (| => operand(values) cmp=a eq ; ^DEFAULT
        INSERT INTO t (a, b) VALUES (1, | => operand(values) cmp=b eq
        INSERT INTO t VALUES (| => operand(values)
        INSERT INTO t VALUES (1), (| => operand(values)
        INSERT INTO t VALUES (1) | => nothing
        INSERT INTO t SELECT * FROM u | => alias(u) @1 ; ^WHERE, -ON DUPLICATE KEY UPDATE
        INSERT INTO t WITH c AS (SELECT 1) SELECT | FROM c => operand(select) item @1
        INSERT INTO FILES('path' = 'x') SELECT | FROM c => operand(select) item @1
        LOAD | => keywords ; ^LABEL
        LOAD LABEL shop.l (| => keywords ; ^DATA INFILE
        LOAD LABEL shop.l (DATA INFILE ('x') | => keywords ; ^INTO TABLE
        LOAD LABEL shop.l (DATA INFILE ('x') INTO TABLE | => table.target
        LOAD LABEL shop.l (DATA INFILE ('x') INTO TABLE t COLUMNS TERMINATED BY ',' (| => column.insert
        LOAD LABEL shop.l (DATA INFILE ('x') INTO TABLE t) | => keywords ; WITH BROKER, PROPERTIES
        EXPORT | => keywords ; ^TABLE
        EXPORT TABLE | => table.target
        EXPORT TABLE t | => keywords ; ^TO
        """)
    }

    @Test func updatesAndDeletes() {
        Self.check("""
        UPDATE | => table.target
        UPDATE t | => keywords ; ^SET, -AS, -JOIN
        UPDATE t SET | => column.set
        UPDATE t SET a | => nothing
        UPDATE t SET t.| => member(t).column
        UPDATE t SET a = | => operand(set) cmp=a eq ; ^DEFAULT
        UPDATE t SET a = 1 | => keywords ; ^WHERE, FROM, -ORDER BY, -LIMIT
        UPDATE t SET a = DEFAULT | => keywords ; ^WHERE, FROM, -AND, -IN
        UPDATE t SET a = 1, | => column.set[a]
        UPDATE t SET a = 1, |, c = 2 WHERE x => column.set[a,c]
        UPDATE t SET |, b = IF(x, 1, 2), c = 2 WHERE d, e => column.set[b,c]
        UPDATE t SET a = u.b FROM | => table.from
        UPDATE t SET a = u.b FROM u | => alias(u) ; ^WHERE, JOIN
        UPDATE t SET a = 1 WHERE | => operand(where) item
        UPDATE t SET a = 1 WHERE b = 1 | => keywords ; ^AND, -GROUP BY, -ORDER BY, -LIMIT
        DELETE | => keywords ; ^FROM
        DELETE FROM | => table.target
        DELETE FROM t | => keywords ; ^WHERE, USING, PARTITION, -AS, -JOIN, -LIMIT
        DELETE FROM t PARTITION p | => keywords ; ^WHERE
        DELETE FROM t WHERE | => operand(where) item
        DELETE FROM t WHERE a = 1 | => keywords ; ^AND, -ORDER BY, -RETURNING
        DELETE FROM t USING | => table.from
        DELETE FROM t USING u | => alias(u) ; ^WHERE, JOIN
        """)
    }

    // MARK: Definitions

    @Test func createTables() {
        Self.check("""
        CREATE | => keywords ; ^TABLE, VIEW, MATERIALIZED VIEW, DATABASE, EXTERNAL CATALOG, OR REPLACE VIEW, -TRIGGER, -PROCEDURE
        CREATE OR | => keywords ; ^REPLACE VIEW
        CREATE TEMPORARY | => keywords ; ^TABLE
        CREATE TABLE | => database new ; ^IF NOT EXISTS
        CREATE TABLE IF NOT EXISTS | => database new
        CREATE TABLE lake.| => member(lake).database new
        CREATE TABLE t | => keywords ; LIKE, AS, PRIMARY KEY
        CREATE TABLE t LIKE | => table.target
        CREATE TABLE t (| => keywords ; ^INDEX
        CREATE TABLE t (id | => dataType ; ^BIGINT, INT, VARCHAR, LARGEINT, HLL, BITMAP
        CREATE TABLE t (id ARRAY<| => dataType ; ^BIGINT
        CREATE TABLE t (id INT | => keywords ; ^NOT NULL, DEFAULT, AUTO_INCREMENT, COMMENT, SUM, REPLACE_IF_NOT_NULL, -UNSIGNED
        CREATE TABLE t (id DECIMAL(10, 2) | => keywords ; ^NOT NULL
        CREATE TABLE t (id INT NOT | => keywords ; NULL
        CREATE TABLE t (id INT NOT NULL | => keywords ; DEFAULT, COMMENT, -NULL, -SUM, -KEY
        CREATE TABLE t (id INT DEFAULT | => keywords ; ^CURRENT_TIMESTAMP, NULL
        CREATE TABLE t (id INT COMMENT | => nothing
        CREATE TABLE t (id INT, b INT AS (| => operand(other) item
        CREATE TABLE t (id INT, | => keywords ; ^INDEX
        CREATE TABLE t (id INT, INDEX i (| => column.ddl(t)
        CREATE TABLE t (id INT, INDEX i (id) | => keywords ; ^USING BITMAP, COMMENT
        CREATE TABLE t (id INT) | => keywords ; ^DUPLICATE KEY, PRIMARY KEY, AGGREGATE KEY, UNIQUE KEY, PARTITION BY, DISTRIBUTED BY HASH, PROPERTIES, ENGINE =, -CHARSET, -AS
        CREATE TABLE t (id) | => keywords ; AS, PRIMARY KEY, -ROLLUP
        CREATE TABLE t (id INT) PRIMARY KEY (id) | => keywords ; ^PARTITION BY, DISTRIBUTED BY HASH, -DUPLICATE KEY, -ENGINE =
        CREATE TABLE t (id INT) ENGINE = | => keywords ; ^OLAP
        CREATE TABLE t (id INT) PRIMARY | => keywords ; ^KEY
        CREATE TABLE t (id INT) PRIMARY KEY (| => column.ddl(t)
        CREATE TABLE t (id INT, dt DATE) DUPLICATE KEY (id, | => column.ddl(t)[id]
        CREATE TABLE t (id INT) DISTRIBUTED | => keywords ; ^BY HASH, BY RANDOM
        CREATE TABLE t (id INT) DISTRIBUTED BY HASH (| => column.ddl(t)
        CREATE TABLE t (id INT) DISTRIBUTED BY HASH (id) | => keywords ; ^BUCKETS, PROPERTIES, ORDER BY, -PRIMARY KEY, -PARTITION BY
        CREATE TABLE t (id INT) DISTRIBUTED BY HASH (id) BUCKETS 4 | => keywords ; PROPERTIES, -BUCKETS, -COMMENT
        CREATE TABLE t (id INT) DISTRIBUTED BY HASH (id) BUCKETS | => nothing
        CREATE TABLE t (id INT) PARTITION | => keywords ; ^BY
        CREATE TABLE t (id INT) PARTITION BY | => column.ddl(t) ; ^RANGE, LIST
        CREATE TABLE t (id INT) PARTITION BY RANGE (| => column.ddl(t)
        CREATE TABLE t (id INT) PARTITION BY RANGE (id) (| => keywords ; ^PARTITION, START
        CREATE TABLE t (id INT) PARTITION BY RANGE (id) (PARTITION p | => keywords ; ^VALUES LESS THAN, -VALUES IN
        CREATE TABLE t (id INT) PARTITION BY LIST (id) (PARTITION p | => keywords ; ^VALUES IN, -VALUES LESS THAN
        CREATE TABLE t (id INT) PARTITION BY RANGE (id) (START ('1') | => keywords ; ^END
        CREATE TABLE t (id INT) PARTITION BY RANGE (id) (START ('1') END ('2') EVERY (INTERVAL 1 | => unit ; ^DAY
        CREATE TABLE t (id INT, dt DATE) PARTITION BY date_trunc('day', | => operand(other) call=DATE_TRUNC
        CREATE TABLE t (id INT, dt DATE) PARTITION BY dt | => keywords ; DISTRIBUTED BY HASH, -PRIMARY KEY
        CREATE TABLE t (id INT) PROPERTIES | => nothing
        CREATE TABLE t (id INT) PROPERTIES (| => property(table)
        CREATE TABLE t (id INT) PROPERTIES ('replication_num' = '1', | => property(table)
        CREATE TABLE t (id INT) PROPERTIES ('replication_num' = | => nothing
        CREATE TABLE t (id INT) COMMENT | => nothing
        CREATE TABLE t AS | => keywords ; ^SELECT
        CREATE TABLE t AS SELECT | FROM u => operand(select) item @1
        CREATE TABLE t PRIMARY KEY (id) AS SELECT | FROM u => operand(select) item @1
        """)
    }

    @Test func createsOfOtherObjects() {
        Self.check("""
        CREATE DATABASE | => catalog new ; ^IF NOT EXISTS
        CREATE DATABASE lake.| => member(lake).database new
        CREATE DATABASE d | => keywords ; PROPERTIES
        CREATE VIEW v | => keywords ; ^AS, COMMENT, SECURITY INVOKER
        CREATE VIEW v AS | => keywords ; ^SELECT
        CREATE VIEW v (a, b) COMMENT 'x' AS SELECT | FROM t => operand(select) item @1
        CREATE OR REPLACE VIEW v AS SELECT a FROM | => table.from @1
        CREATE MATERIALIZED | => keywords ; ^VIEW
        CREATE MATERIALIZED VIEW | => database new ; ^IF NOT EXISTS
        CREATE MATERIALIZED VIEW m | => keywords ; ^REFRESH ASYNC, REFRESH MANUAL, PARTITION BY, DISTRIBUTED BY HASH, PROPERTIES, AS
        CREATE MATERIALIZED VIEW m REFRESH | => keywords ; ^ASYNC, MANUAL, DEFERRED
        CREATE MATERIALIZED VIEW m REFRESH ASYNC | => keywords ; START, EVERY, PARTITION BY, -COMMENT, -REFRESH MANUAL
        CREATE MATERIALIZED VIEW m REFRESH ASYNC START ('x') | => keywords ; ^EVERY, -AS
        CREATE MATERIALIZED VIEW m REFRESH ASYNC EVERY (INTERVAL 1 | => unit ; ^DAY
        CREATE MATERIALIZED VIEW m DISTRIBUTED BY HASH (| => column.ddl(m)
        CREATE MATERIALIZED VIEW m PROPERTIES (| => property(materializedView)
        CREATE MATERIALIZED VIEW m REFRESH MANUAL AS SELECT | FROM t => operand(select) item @1
        CREATE INDEX i | => keywords ; ^ON
        CREATE INDEX i ON | => table.target
        CREATE INDEX i ON t | => nothing
        CREATE INDEX i ON t (| => column.ddl(t)
        CREATE INDEX i ON shop.t (a, | => column.ddl(shop.t)[a]
        CREATE INDEX i ON t (a) | => keywords ; ^USING BITMAP, COMMENT
        CREATE EXTERNAL | => keywords ; ^CATALOG, TABLE
        CREATE EXTERNAL CATALOG lake | => keywords ; COMMENT, PROPERTIES
        CREATE ROUTINE | => keywords ; ^LOAD
        CREATE ROUTINE LOAD j | => keywords ; ^ON
        CREATE ROUTINE LOAD j ON | => table.target
        CREATE ROUTINE LOAD j ON t | => keywords ; COLUMNS, WHERE, PROPERTIES, FROM KAFKA
        CREATE ROUTINE LOAD j ON t COLUMNS (| => column.ddl(t)
        CREATE ROUTINE LOAD j ON t COLUMNS (a) | => keywords ; ^PROPERTIES, FROM KAFKA, -WHERE
        CREATE ROUTINE LOAD j ON t COLUMNS (a), | => keywords ; WHERE, -PROPERTIES
        CREATE ROUTINE LOAD j ON t WHERE | => operand(where) item
        CREATE PIPE p | => keywords ; ^AS
        CREATE PIPE p AS | => keywords ; ^INSERT INTO
        CREATE PIPE p AS INSERT INTO | => table.target @1
        CREATE FUNCTION f(| => dataType
        CREATE FUNCTION f(INT) | => keywords ; ^RETURNS
        CREATE FUNCTION f(INT) RETURNS | => dataType
        CREATE USER 'a'@'%' | => keywords ; ^IDENTIFIED BY
        """)
    }

    @Test func alterTables() {
        Self.check("""
        ALTER | => keywords ; ^TABLE, MATERIALIZED VIEW
        ALTER TABLE | => table.target
        ALTER TABLE t | => keywords ; ^ADD COLUMN, DROP COLUMN, MODIFY COLUMN, RENAME COLUMN, ADD PARTITION, SWAP WITH, -CHANGE COLUMN
        ALTER TABLE t ADD | => keywords ; ^COLUMN, PARTITION, INDEX, ROLLUP
        ALTER TABLE t ADD COLUMN | => nothing
        ALTER TABLE t ADD COLUMN x | => dataType
        ALTER TABLE t ADD COLUMN x INT | => keywords ; ^NOT NULL, AFTER, FIRST
        ALTER TABLE t ADD COLUMN x INT AFTER | => column.ddl(t)
        ALTER TABLE t ADD INDEX i (| => column.ddl(t)
        ALTER TABLE t ADD PARTITION | => keywords ; IF NOT EXISTS
        ALTER TABLE t ADD PARTITION p | => keywords ; VALUES LESS THAN, VALUES IN
        ALTER TABLE t DROP | => keywords ; ^COLUMN, PARTITION, INDEX, ROLLUP
        ALTER TABLE t DROP COLUMN | => column.ddl(t)
        ALTER TABLE t DROP INDEX | => nothing
        ALTER TABLE t MODIFY COLUMN | => column.ddl(t)
        ALTER TABLE t MODIFY COLUMN a | => dataType
        ALTER TABLE t RENAME COLUMN | => column.ddl(t)
        ALTER TABLE t RENAME COLUMN a | => keywords ; ^TO
        ALTER TABLE t SWAP WITH | => table.target
        ALTER TABLE t ORDER BY (| => column.ddl(t)
        ALTER TABLE t DISTRIBUTED BY HASH (| => column.ddl(t)
        ALTER TABLE t SET (| => property(table)
        ALTER TABLE t ADD COLUMN a INT, | => keywords ; ^ADD COLUMN
        ALTER TABLE t ADD COLUMN a INT, DROP COLUMN | => column.ddl(t)
        ALTER TABLE lake.web.t DROP COLUMN | => column.ddl(lake.web.t)
        ALTER VIEW | => table.view
        ALTER VIEW v | => keywords ; ^AS
        ALTER VIEW v AS SELECT | FROM t => operand(select) item @1
        ALTER MATERIALIZED VIEW | => table.materializedView
        ALTER MATERIALIZED VIEW m | => keywords ; ^ACTIVE, REFRESH ASYNC, SWAP WITH
        ALTER MATERIALIZED VIEW m SWAP WITH | => table.materializedView
        ALTER MATERIALIZED VIEW m SET (| => property(materializedView)
        ALTER DATABASE | => database
        ALTER CATALOG | => catalog
        ALTER SYSTEM | => keywords ; ^ADD BACKEND
        """)
    }

    @Test func dropsAndTheLike() {
        Self.check("""
        DROP | => keywords ; ^TABLE, VIEW, MATERIALIZED VIEW, DATABASE, CATALOG, -TRIGGER
        DROP TABLE | => table.target ; ^IF EXISTS
        DROP TABLE IF EXISTS | => table.target ; none
        DROP TABLE IF | => keywords ; ^EXISTS
        DROP TABLE a | => keywords ; ^FORCE
        DROP TEMPORARY TABLE | => table.target
        DROP VIEW | => table.view
        DROP MATERIALIZED VIEW | => table.materializedView
        DROP MATERIALIZED VIEW IF EXISTS | => table.materializedView
        DROP DATABASE | => database
        DROP DATABASE d | => keywords ; ^FORCE
        DROP CATALOG | => catalog
        DROP TASK | => keywords ; ^IF EXISTS
        DROP INDEX i | => keywords ; ^ON
        DROP INDEX i ON us| => table.target
        TRUNCATE | => keywords ; ^TABLE
        TRUNCATE TABLE | => table.target
        TRUNCATE TABLE t | => keywords ; ^PARTITION
        RECOVER | => keywords ; ^DATABASE, TABLE, PARTITION
        RECOVER PARTITION p | => keywords ; ^FROM
        RECOVER PARTITION p FROM | => table.target
        """)
    }

    // MARK: Administration

    @Test func shows() {
        Self.check("""
        SHOW | => keywords ; ^TABLES, DATABASES, CATALOGS, MATERIALIZED VIEWS, PARTITIONS FROM, ROUTINE LOAD, BACKENDS, RESOURCE GROUPS, -TRIGGERS
        SHOW FULL | => keywords ; TABLES, COLUMNS FROM, PROCESSLIST
        SHOW TABLES | => keywords ; ^FROM, LIKE, WHERE
        SHOW TABLES FROM | => database
        SHOW TABLES FROM lake.| => member(lake).database
        SHOW TABLES FROM shop | => keywords ; ^LIKE, WHERE, -FROM
        SHOW TABLES LIKE | => nothing
        SHOW TABLES LIKE 'u%' | => nothing
        SHOW TABLES WHERE | => operand(where) item
        SHOW DATABASES | => keywords ; ^FROM, LIKE
        SHOW DATABASES FROM | => catalog
        SHOW COLUMNS FROM | => table.target
        SHOW PARTITIONS | => keywords ; ^FROM
        SHOW PARTITIONS FROM | => table.target
        SHOW PARTITIONS FROM t | => keywords ; WHERE
        SHOW TABLET | => keywords ; FROM
        SHOW TABLET FROM | => table.target
        show index from | => table.target
        SHOW INDEX FROM lake.web.| => member(lake.web).table.target
        SHOW CREATE | => keywords ; ^TABLE, VIEW, MATERIALIZED VIEW, DATABASE, CATALOG
        SHOW CREATE TABLE | => table.target
        SHOW CREATE VIEW | => table.view
        SHOW CREATE MATERIALIZED VIEW | => table.materializedView
        SHOW CREATE CATALOG | => catalog
        SHOW LOAD | => keywords ; FROM, WHERE, -LIKE
        SHOW LOAD FROM | => database
        SHOW LOAD WHERE | => operand(where) item
        SHOW ROUTINE LOAD | => keywords ; FROM, TASK
        SHOW VARIABLES | => keywords ; ^LIKE, WHERE, -FROM
        SHOW FULL PROCESSLIST | => nothing
        SHOW BACKENDS | => nothing
        """)
    }

    @Test func sessionsAndTransactions() {
        Self.check("""
        | => statementStart ; ^SELECT, INSERT OVERWRITE, REFRESH MATERIALIZED VIEW, -REPLACE INTO
        SELECT 1; | => statementStart
        USE | => database
        USE lake.| => member(lake).database
        SET | => keywords ; ^CATALOG, GLOBAL, SESSION
        SET CATALOG | => catalog
        SET CATALOG lake | => nothing
        SET GLOBAL query_timeout | => nothing
        SET query_timeout = | => operand(other) ; ^DEFAULT
        SET @a = | => operand(other)
        SET a = 1, | => keywords ; SESSION
        SET ROLE | => keywords ; ^ALL, NONE
        START | => keywords ; ^TRANSACTION
        KILL | => keywords ; ^QUERY, CONNECTION
        KILL QUERY | => nothing
        BEGIN | => keywords ; ^WORK
        PREPARE p | => keywords ; ^FROM
        PREPARE p FROM | => keywords ; ^SELECT
        PREPARE p FROM SELECT | FROM t => operand(select) item
        """)
    }

    @Test func explains() {
        Self.check("""
        EXPLAIN | => keywords ; ^SELECT, ANALYZE, COSTS, VERBOSE, -FORMAT=JSON
        DESC | => explainTarget
        DESCRIBE us| => explainTarget
        DESCRIBE t | => column.ddl(t) ; ^ALL
        DESC shop.| => member(shop).table.target
        EXPLAIN SELECT | FROM t => operand(select) item
        EXPLAIN ANALYZE | => keywords ; ^SELECT
        EXPLAIN COSTS SELECT * FROM | => table.from
        EXPLAIN VERBOSE UPDATE | => table.target
        TRACE | => keywords ; ^TIMES, LOGS, REASON
        TRACE TIMES | => keywords ; SELECT, -UPDATE
        TRACE TIMES OPTIMIZER SELECT | FROM t => operand(select) item
        """)
    }

    @Test func jobsAndMaterializedViews() {
        Self.check("""
        REFRESH | => keywords ; ^MATERIALIZED VIEW, EXTERNAL TABLE
        REFRESH MATERIALIZED VIEW | => table.materializedView
        REFRESH MATERIALIZED VIEW m | => keywords ; ^PARTITION START, FORCE, WITH SYNC MODE, -END
        REFRESH MATERIALIZED VIEW m PARTITION START ('a') | => keywords ; ^END, -FORCE
        REFRESH MATERIALIZED VIEW m FORCE | => keywords ; ^WITH SYNC MODE, -PARTITION START
        REFRESH EXTERNAL TABLE | => table.target
        CANCEL | => keywords ; ^LOAD, REFRESH MATERIALIZED VIEW
        CANCEL REFRESH MATERIALIZED VIEW | => table.materializedView
        CANCEL ALTER TABLE COLUMN FROM | => table.target
        CANCEL LOAD | => keywords ; ^FROM, WHERE
        CANCEL LOAD FROM | => database
        CANCEL LOAD WHERE | => operand(where) item
        PAUSE | => keywords ; ^ROUTINE LOAD FOR
        PAUSE ROUTINE LOAD FOR | => database new
        SUBMIT | => keywords ; ^TASK
        SUBMIT TASK | => keywords ; ^AS, SCHEDULE EVERY, -EVERY
        SUBMIT TASK t SCHEDULE EVERY (INTERVAL 1 DAY) | => keywords ; AS, -EVERY
        SUBMIT TASK t SCHEDULE | => keywords ; ^START, EVERY
        SUBMIT TASK t SCHEDULE EVERY (INTERVAL 1 | => unit ; ^DAY, -MONTH
        SUBMIT TASK t AS | => keywords ; ^INSERT INTO, INSERT OVERWRITE
        SUBMIT TASK t AS INSERT OVERWRITE | => table.target
        ANALYZE | => keywords ; ^TABLE, FULL TABLE, PROFILE FROM
        ANALYZE TABLE | => table.target
        ANALYZE TABLE t | => keywords ; ^UPDATE HISTOGRAM ON, WITH SYNC MODE
        ANALYZE FULL TABLE t | => keywords ; -UPDATE HISTOGRAM ON, WITH SYNC MODE
        ANALYZE TABLE t UPDATE HISTOGRAM ON a WITH 10 | => keywords ; ^BUCKETS
        ANALYZE TABLE t (| => column.ddl(t)
        ANALYZE TABLE t UPDATE HISTOGRAM ON | => column.ddl(t)
        ANALYZE TABLE t UPDATE HISTOGRAM ON a, | => column.ddl(t)[a]
        ADMIN | => keywords ; ^SHOW REPLICA STATUS FROM
        ADMIN SHOW REPLICA DISTRIBUTION FROM | => table.target
        ADMIN REPAIR TABLE | => table.target
        BACKUP | => keywords ; ^SNAPSHOT
        BACKUP SNAPSHOT shop.s | => keywords ; ^TO
        BACKUP SNAPSHOT shop.s TO r | => keywords ; ^ON
        BACKUP SNAPSHOT shop.s TO r ON (| => table.target
        RESTORE SNAPSHOT shop.s | => keywords ; ^FROM
        RESTORE SNAPSHOT shop.s FROM r ON (a, | => table.target
        """)
    }

    @Test func privileges() {
        Self.check("""
        GRANT | => keywords ; ^SELECT, INSERT, ALL PRIVILEGES
        GRANT SELECT | => keywords ; ^ON, -TO
        GRANT editor | => keywords ; ^TO, -ON
        GRANT SELECT, | => keywords ; ^SELECT
        GRANT ALL | => keywords ; ^PRIVILEGES, ON
        GRANT SELECT ON | => table.target ; ^TABLE, ALL TABLES IN DATABASE, VIEW, DATABASE, CATALOG
        GRANT SELECT ON TABLE us| => table.target
        GRANT SELECT ON MATERIALIZED VIEW | => table.materializedView
        GRANT SELECT ON ALL TABLES IN DATABASE | => database
        GRANT USAGE ON CATALOG | => catalog
        GRANT SELECT ON us| => table.target
        GRANT SELECT ON shop.| => member(shop).table.target
        GRANT SELECT ON TABLE t | => keywords ; ^TO
        GRANT SELECT ON TABLE t TO | => keywords ; ^USER, ROLE
        GRANT SELECT ON TABLE t TO USER a | => keywords ; ^WITH GRANT OPTION
        REVOKE ALL ON TABLE us| => table.target
        REVOKE SELECT ON TABLE t | => keywords ; ^FROM
        """)
    }

    // MARK: Odd cursors

    @Test func insideTokensNothingIsOffered() {
        let text = "SELECT 'abc' FROM t"
        #expect(Self.locate(text, cursor: 9).slot == .nothing)
        let comment = "SELECT a /* x */ FROM t"
        let lexer = SQLLexer(comment)
        let outline = SQLOutline.parse(tokens: lexer.tokens(), lexer: lexer)
        let inComment = CompletionPosition.locate(tokens: lexer.tokens(), lexer: lexer, cursor: 12, outline: outline)
        #expect(inComment.slot == .nothing, "comments among the tokens do no harm")
        let after = CompletionPosition.locate(tokens: lexer.tokens(), lexer: lexer, cursor: 17, outline: outline)
        #expect(after.keywords.first == "FROM")
    }

    @Test func cursorsOutsideTheTextAreClamped() {
        #expect(Self.locate("SELECT a FROM t WHERE ", cursor: 10_000).slot != .nothing)
        #expect(Self.locate("SELECT a FROM t", cursor: -5).slot == .statementStart)
    }

    @Test func aClauseWordTouchingADotIsAName() {
        #expect(Self.describe(Self.locate("SELECT o.from", cursor: 9)) == "member(o).column")
        #expect(Self.describe(Self.locate("SELECT * FROM t WHERE order.", cursor: 28)) == "member(order).column")
    }

    // MARK: Descriptions

    /// Cases as text, one per line: `SQL with | at the cursor => slot ; keywords`. A keyword is expected among those
    /// offered, `-keyword` is not, `^keyword` comes first; `none` expects none.
    static func check(_ table: String, sourceLocation: SourceLocation = #_sourceLocation) {
        for line in table.components(separatedBy: "\n") {
            let halves = line.components(separatedBy: " => ")
            guard halves.count == 2, let expectation = halves.last, let marked = halves.first else {
                Issue.record("no case: \(line)", sourceLocation: sourceLocation)
                continue
            }
            let parts = expectation.components(separatedBy: " ; ")
            let position = locate(marked)
            let found: String = describe(position)
            let expected: String = parts[0].trimmingCharacters(in: .whitespaces)
            #expect(found == expected, "\(marked)", sourceLocation: sourceLocation)
            if parts.count > 1 { checkKeywords(position, parts[1], marked, sourceLocation) }
        }
    }

    private static func checkKeywords(_ position: CompletionPosition, _ expectation: String, _ marked: String,
                                      _ sourceLocation: SourceLocation) {
        for item in expectation.components(separatedBy: ", ") {
            let offered: String = position.keywords.joined(separator: ", ")
            if item == "none" {
                #expect(position.keywords.isEmpty, "\(marked): \(offered)", sourceLocation: sourceLocation)
            } else if item.hasPrefix("^") {
                let keyword = String(item.dropFirst())
                #expect(position.keywords.first == keyword, "\(marked): \(offered)", sourceLocation: sourceLocation)
            } else if item.hasPrefix("-") {
                let keyword = String(item.dropFirst())
                #expect(!position.keywords.contains(keyword), "\(marked): \(offered)", sourceLocation: sourceLocation)
            } else {
                #expect(position.keywords.contains(item), "\(marked) lacks \(item): \(offered)", sourceLocation: sourceLocation)
            }
        }
    }

    /// `|` marks the caret; the name it is in or after is the one being completed.
    static func locate(_ marked: String) -> CompletionPosition {
        let caret = (marked as NSString).range(of: "|").location
        guard caret != NSNotFound else { return .nothing }
        let text = (marked as NSString).replacingCharacters(in: NSRange(location: caret, length: 1), with: "")
        let name = SQLLexer(text).tokens().first { (token: SQLToken) -> Bool in
            let isName = token.kind == .identifier || token.kind == .keyword || token.kind == .quotedIdentifier || token.kind == .number
            return isName && token.range.lowerBound < caret && caret <= token.range.upperBound
        }
        return locate(text, cursor: name?.range.lowerBound ?? caret)
    }

    static func locate(_ text: String, cursor: Int) -> CompletionPosition {
        let lexer = SQLLexer(text)
        let tokens = SQLOutlineTests.significantTokens(of: lexer)
        let outline = SQLOutline.parse(tokens: tokens, lexer: lexer)
        return CompletionPosition.locate(tokens: tokens, lexer: lexer, cursor: cursor, outline: outline)
    }

    /// The slot in short; ` @n` when the cursor is in block n > 0.
    static func describe(_ position: CompletionPosition) -> String {
        var text = describe(position.slot)
        if position.isNewName { text += " new" }
        if position.block > 0 { text += " @\(position.block)" }
        return text
    }

    private static func describe(_ slot: CompletionPosition.Slot) -> String {
        switch slot {
        case .nothing: "nothing"
        case .keywords: "keywords"
        case .statementStart: "statementStart"
        case .explainTarget: "explainTarget"
        case let .table(role): "table.\(role)"
        case .database: "database"
        case .catalog: "catalog"
        case let .tableAlias(path): "alias(\(path.joined(separator: ".")))"
        case let .operand(operand): "operand" + describe(operand)
        case let .joinCondition(operand): "join" + describe(operand)
        case let .column(role, listed): "column.\(describe(role))" + (listed.isEmpty ? "" : "[\(listed.joined(separator: ","))]")
        case let .member(path, member): "member(\(path.joined(separator: "."))).\(describe(member))"
        case .dataType: "dataType"
        case let .property(properties): "property(\(properties))"
        case .intervalUnit: "unit"
        }
    }

    private static func describe(_ role: CompletionPosition.ColumnRole) -> String {
        switch role {
        case .insertColumn: "insert"
        case .setTarget: "set"
        case .using: "using"
        case .excluded: "excluded"
        case let .ddl(table): "ddl(\(table.joined(separator: ".")))"
        }
    }

    private static func describe(_ member: CompletionPosition.Member) -> String {
        switch member {
        case .column: "column"
        case let .table(role): "table.\(role)"
        case .database: "database"
        }
    }

    private static func describe(_ operand: CompletionPosition.Operand) -> String {
        var parts: [String] = ["(\(operand.clause))"]
        if operand.startsItem { parts.append("item") }
        if let path = operand.comparedWith { parts.append("cmp=" + path.joined(separator: ".")) }
        if operand.isEquality { parts.append("eq") }
        if let call = operand.call { parts.append("call=" + call) }
        if !operand.listed.isEmpty {
            let names: [String] = operand.listed.map { $0.joined(separator: ".") }
            parts.append("listed=" + names.joined(separator: ","))
        }
        if operand.ordersSetOperation { parts.append("result") }
        return parts.joined(separator: " ")
    }
}
