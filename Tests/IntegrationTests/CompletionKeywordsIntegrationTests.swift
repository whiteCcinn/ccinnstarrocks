import Foundation
import Testing
@testable import CcinnStarRocksKit
@testable import StarRocksKit

/// What completion offers at every place of a set of statements, put there, in front of a `)` that fits nowhere: the parser
/// must get past it. Nothing is executed: a syntax error stops before analysis, and what the `)` completes is about a
/// database that does not exist.
///
/// Checked on the newest release the keywords were written for; older ones lack some words, which is no error here.
@Suite("Completion keywords on StarRocks", .enabled(if: IntegrationEnvironment.isEnabled), .serialized)
struct CompletionKeywordsIntegrationTests {
    /// One statement for every part of the grammar the position reader knows.
    static let corpus: [String] = """
    SELECT DISTINCT a, t.b AS x, COUNT(*) n FROM nodb.t AS t LEFT JOIN u ON u.id = t.id WHERE a BETWEEN 1 AND 2 AND b IS NOT NULL GROUP BY a HAVING n > 1 QUALIFY n = 1 ORDER BY a DESC NULLS LAST LIMIT 5 OFFSET 10
    SELECT CASE a WHEN 1 THEN 2 ELSE 3 END FROM t WHERE a NOT IN (1, 2) OR NOT EXISTS (SELECT 1 FROM v)
    SELECT * EXCLUDE (a) FROM t JOIN [BROADCAST] u ON t.a = u.a LEFT SEMI JOIN w ON w.a = t.a
    SELECT SUM(a) FILTER (WHERE b = 1), SUM(a) OVER (PARTITION BY b ORDER BY c ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) FROM t
    SELECT LAG(a) IGNORE NULLS OVER (ORDER BY b), GROUP_CONCAT(a ORDER BY b SEPARATOR ','), ARRAY_AGG(a ORDER BY b) FROM t
    SELECT CAST(a AS ARRAY<INT>), EXTRACT(YEAR FROM d), TIMESTAMPDIFF(DAY, a, b), d + INTERVAL 1 DAY FROM t
    SELECT a FROM t FOR VERSION AS OF 3 PARTITION (p) TABLET (1) x WHERE a = 1 AND b LIKE 'x'
    SELECT a FROM t GROUP BY GROUPING SETS ((a), ()) ORDER BY a ASC
    SELECT a FROM t, LATERAL unnest(b) AS u (c) WHERE c = 1
    SELECT a FROM t UNION ALL SELECT b FROM u EXCEPT SELECT c FROM v ORDER BY a LIMIT 1
    (SELECT a FROM t) UNION (SELECT b FROM u) ORDER BY a
    SELECT * FROM (SELECT a FROM t) d JOIN (VALUES (1, 2)) v ON d.a = v.a
    SELECT a FROM t INTO OUTFILE 's3://x' FORMAT AS CSV PROPERTIES ('a' = 'b')
    WITH RECURSIVE r (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM r) SELECT * FROM r
    INSERT INTO nodb.t PARTITION (p) (a, b) VALUES (1, DEFAULT)
    INSERT INTO t WITH LABEL l (a) SELECT a FROM u
    INSERT OVERWRITE t BY NAME SELECT a FROM u
    UPDATE t SET a = 1, b = DEFAULT FROM u JOIN v ON u.a = v.a WHERE t.a = u.a
    DELETE FROM t PARTITION (p) WHERE a = 1
    DELETE FROM t USING u WHERE t.a = u.a
    EXPLAIN COSTS SELECT a FROM t
    EXPLAIN ANALYZE SELECT a FROM t
    TRACE TIMES SELECT a FROM t
    CREATE TABLE IF NOT EXISTS nodb.t (a INT NOT NULL DEFAULT '1' COMMENT 'x', b INT, INDEX i (a) USING BITMAP) PRIMARY KEY (a) PARTITION BY RANGE (a) (PARTITION p VALUES LESS THAN ('1')) DISTRIBUTED BY HASH (a) BUCKETS 4 PROPERTIES ('a' = 'b')
    CREATE TABLE t (a INT) PARTITION BY RANGE (a) (START ('1') END ('2') EVERY (INTERVAL 1 DAY)) DISTRIBUTED BY RANDOM
    CREATE TABLE t PRIMARY KEY (a) AS SELECT a FROM u
    CREATE TABLE t LIKE u
    CREATE TEMPORARY TABLE t (a INT)
    CREATE DATABASE IF NOT EXISTS d PROPERTIES ('a' = 'b')
    CREATE OR REPLACE VIEW v (a) COMMENT 'x' AS SELECT a FROM t
    CREATE MATERIALIZED VIEW m DISTRIBUTED BY HASH (a) REFRESH ASYNC START ('2024-01-01') EVERY (INTERVAL 1 DAY) PROPERTIES ('a' = 'b') AS SELECT a FROM t
    CREATE INDEX i ON t (a) USING BITMAP COMMENT 'x'
    CREATE EXTERNAL CATALOG lake COMMENT 'x' PROPERTIES ('a' = 'b')
    CREATE ROUTINE LOAD j ON t COLUMNS (a, b), WHERE a = 1 PROPERTIES ('a' = 'b') FROM KAFKA ('a' = 'b')
    CREATE PIPE p PROPERTIES ('a' = 'b') AS INSERT INTO t SELECT a FROM u
    CREATE USER 'a' IDENTIFIED BY 'x'
    ALTER TABLE t ADD COLUMN a INT NOT NULL AFTER b, DROP COLUMN c
    ALTER TABLE t ADD PARTITION p VALUES LESS THAN ('1')
    CREATE TABLE t (a INT) PARTITION BY LIST (a) (PARTITION p VALUES IN ('1'))
    CREATE TABLE t (a INT, b BIGINT SUM NOT NULL DEFAULT '0' COMMENT 'x') ENGINE = OLAP AGGREGATE KEY (a) COMMENT 'x' PARTITION BY date_trunc('day', a) DISTRIBUTED BY RANDOM BUCKETS 4 ORDER BY (a) PROPERTIES ('a' = 'b')
    CREATE MATERIALIZED VIEW m COMMENT 'x' PARTITION BY a REFRESH MANUAL AS SELECT a FROM t
    CREATE FUNCTION f(INT) RETURNS INT PROPERTIES ('a' = 'b')
    CREATE ROLE r
    CREATE RESOURCE GROUP g TO (user = 'a') WITH ('a' = 'b')
    CREATE INDEX i ON t (a) COMMENT 'x'
    ALTER DATABASE d SET DATA QUOTA 1
    ALTER CATALOG lake SET ('a' = 'b')
    ALTER MATERIALIZED VIEW m SWAP WITH n
    ALTER ROUTINE LOAD FOR j PROPERTIES ('a' = 'b')
    ALTER SYSTEM ADD BACKEND 'a:1'
    DROP DATABASE d FORCE
    DROP TEMPORARY TABLE t
    DROP CATALOG lake
    DROP STATS t
    REFRESH EXTERNAL TABLE t PARTITION ('a')
    ANALYZE SAMPLE TABLE t ALL COLUMNS WITH ASYNC MODE PROPERTIES ('a' = 'b')
    ANALYZE TABLE t DROP HISTOGRAM ON a
    ADMIN REPAIR TABLE t PARTITION (p)
    ADMIN SET FRONTEND CONFIG ('a' = 'b')
    CANCEL ALTER TABLE COLUMN FROM t
    SET DEFAULT ROLE NONE TO 'a'
    SET PASSWORD FOR 'a' = 'x'
    SET GLOBAL a = DEFAULT, SESSION b = ON
    BEGIN WORK
    COMMIT WORK
    START TRANSACTION
    SUBMIT TASK t SCHEDULE START ('a') EVERY (INTERVAL 1 DAY) PROPERTIES ('a' = 'b') AS INSERT INTO t SELECT a FROM u
    PREPARE p FROM SELECT a FROM t
    ALTER TABLE t MODIFY COLUMN a BIGINT
    ALTER TABLE t RENAME COLUMN a TO b
    ALTER VIEW v AS SELECT a FROM t
    ALTER MATERIALIZED VIEW m REFRESH ASYNC
    DROP TABLE IF EXISTS t FORCE
    DROP MATERIALIZED VIEW m
    DROP INDEX i ON t
    TRUNCATE TABLE t PARTITION (p)
    RECOVER PARTITION p FROM t
    SHOW TABLES FROM nodb LIKE 'a'
    SHOW FULL COLUMNS FROM t
    SHOW PARTITIONS FROM t WHERE a = 1
    SHOW CREATE TABLE t
    SHOW LOAD FROM nodb WHERE a = 1
    SHOW LOAD ALL FROM nodb
    SHOW EXPORT FROM nodb
    SHOW DELETE FROM nodb
    SHOW TRANSACTION FROM nodb
    SHOW ROUTINE LOAD FROM nodb
    SHOW ALL ROUTINE LOAD FROM nodb
    SHOW STREAM LOAD FROM nodb
    SHOW ALTER TABLE COLUMN FROM nodb
    SHOW ALTER MATERIALIZED VIEW FROM nodb
    SHOW MATERIALIZED VIEWS FROM nodb LIKE 'a'
    SHOW FUNCTIONS FROM nodb LIKE 'a'
    SHOW FULL TABLES FROM nodb LIKE 'a'
    SHOW TEMPORARY TABLES FROM nodb
    SHOW TABLE STATUS FROM nodb LIKE 'a'
    SHOW DYNAMIC PARTITION TABLES FROM nodb
    SHOW PIPES FROM nodb
    SHOW BACKUP FROM nodb
    SHOW RESTORE FROM nodb
    SHOW DATABASES FROM lake LIKE 'a'
    SHOW CATALOGS LIKE 'a'
    SHOW INDEX FROM t
    SHOW TABLET FROM t
    SHOW TEMPORARY PARTITIONS FROM t
    SHOW DATA FROM t
    SHOW DATA DISTRIBUTION FROM t
    SHOW STATS META WHERE a = 1
    SHOW ANALYZE STATUS WHERE a = 1
    SHOW STATUS LIKE 'a'
    SHOW CHARACTER SET LIKE 'a'
    SHOW COLLATION LIKE 'a'
    SHOW STORAGE VOLUMES LIKE 'a'
    SHOW WAREHOUSES LIKE 'a'
    SHOW PROFILELIST LIMIT 1
    SHOW ROUTINE LOAD FOR j
    SHOW VARIABLES LIKE 'a'
    SET CATALOG lake
    SET SESSION query_timeout = 1
    SET ROLE ALL
    KILL QUERY 1
    REFRESH MATERIALIZED VIEW m PARTITION START ('a') END ('b') FORCE WITH SYNC MODE
    CANCEL LOAD FROM nodb WHERE a = 1
    CANCEL REFRESH MATERIALIZED VIEW m
    PAUSE ROUTINE LOAD FOR j
    SUBMIT TASK t SCHEDULE EVERY (INTERVAL 1 DAY) AS INSERT INTO t SELECT a FROM u
    ANALYZE FULL TABLE t (a) WITH SYNC MODE
    ANALYZE TABLE t UPDATE HISTOGRAM ON a WITH 10 BUCKETS
    ADMIN SHOW REPLICA STATUS FROM t
    GRANT SELECT ON TABLE t TO USER 'a' WITH GRANT OPTION
    GRANT SELECT ON ALL TABLES IN DATABASE nodb TO ROLE r
    REVOKE SELECT ON TABLE t FROM USER 'a'
    LOAD LABEL nodb.l (DATA INFILE ('f') INTO TABLE t COLUMNS TERMINATED BY ',' (a, b)) WITH BROKER
    EXPORT TABLE t PARTITION (p) TO 's3://x' PROPERTIES ('a' = 'b')
    BACKUP SNAPSHOT nodb.s TO r ON (t)
    RESTORE SNAPSHOT nodb.s FROM r ON (t)
    """.components(separatedBy: "\n")

    /// What may stand between a keyword and the `)`: the parser reports some unfinished clauses at the clause itself.
    static let continuations = ["", " c", " 'x'", " ('x')", " (c)", " 1", " = 1", " (SELECT 1)", " [c"]

    struct Offer: Sendable {
        let before: String
        let keyword: String
    }

    /// What is offered between every two words of the corpus. A keyword offered after the same word (or after a name, a
    /// literal) of the same kind of statement in the same clause is looked at once.
    static func offers() -> [Offer] {
        var seen = Set<String>()
        var offers: [Offer] = []
        for statement in corpus {
            let lexer = SQLLexer(statement)
            var place = ""
            for token in lexer.tokens() {
                let before = lexer.text(in: 0..<token.range.lowerBound)
                // Inside a word and its parenthesis or dot nothing is typed.
                let isOpen: Bool = before.last.map { " ([<,".contains($0) } ?? true
                for keyword in isOpen ? keywords(after: before) : [] where seen.insert("\(place)|\(keyword)").inserted {
                    offers.append(Offer(before: before, keyword: keyword))
                }
                place = Self.place(after: token, place, lexer)
            }
        }
        return offers
    }

    /// The statement's first word, the last reserved one, and what `token` is.
    private static func place(after token: SQLToken, _ place: String, _ lexer: SQLLexer) -> String {
        let word = lexer.text(of: token).uppercased()
        let parts = place.split(separator: " ").map(String.init)
        let isReserved = token.kind == .keyword && CompletionKeywords.reserved.contains(word)
        let last: String = token.kind == .keyword || token.kind == .punctuation || token.kind == .operator ? word : "\(token.kind)"
        return [parts.first ?? word, isReserved || parts.count < 2 ? word : parts[1], last].joined(separator: " ")
    }

    private static func keywords(after text: String) -> [String] {
        let lexer = SQLLexer(text)
        let tokens = lexer.tokens()
        let outline = SQLOutline.parse(tokens: tokens, lexer: lexer)
        return CompletionPosition.locate(tokens: tokens, lexer: lexer, cursor: lexer.units.count, outline: outline).keywords
    }

    @Test(arguments: IntegrationEnvironment.targets)
    func theParserAcceptsEveryKeywordOffered(target: IntegrationEnvironment.Target) async throws {
        let client = try await IntegrationEnvironment.client(target)
        defer { Task { await client.close() } }
        guard let release = client.serverInfo.releaseVersion, (release.major, release.minor) >= (4, 1) else { return }
        let session = client.openSession()
        var refused: [String] = []
        for offer in Self.offers() where try await !Self.accepts(offer.before + offer.keyword, in: session) {
            refused.append("\(offer.before)⟨\(offer.keyword)⟩")
        }
        await session.close()
        #expect(refused.isEmpty, "\(refused.count): \(refused.joined(separator: "\n"))")
    }

    private static func accepts(_ text: String, in session: SQLSession) async throws -> Bool {
        for continuation in continuations where try await parses(text + continuation, in: session) { return true }
        return false
    }

    /// Words completion writes without back-quotes are names for the server too.
    @Test(arguments: IntegrationEnvironment.targets)
    func everyReservedWordIsBackQuoted(target: IntegrationEnvironment.Target) async throws {
        let client = try await IntegrationEnvironment.client(target)
        defer { Task { await client.close() } }
        let session = client.openSession()
        var unquoted: [String] = []
        for word in SQLKeywords.all.union(SQLFunctions.names).sorted() where CompletionEngine.quoteIfNeeded(word) == word {
            if try await !Self.parses("SELECT 1 AS \(word)", in: session) { unquoted.append(word) }
        }
        await session.close()
        #expect(unquoted.isEmpty, "\(unquoted)")
    }

    /// Whether the parser reads `text` up to its end: it either accepts it with `)` after it or fails there.
    private static func parses(_ text: String, in session: SQLSession) async throws -> Bool {
        do {
            _ = try await session.run(text + " )")
            return true
        } catch let error as StarRocksError where error.kind == .server {
            guard error.message.contains("syntax error"), let column = column(of: error.message) else { return true }
            return column >= text.utf16.count
        }
    }

    /// `Getting syntax error at line 1, column 12. …` → 12.
    private static func column(of message: String) -> Int? {
        guard let range = message.range(of: "column ") else { return nil }
        return Int(message[range.upperBound...].prefix { $0.isNumber })
    }
}
