import Foundation
import Testing
@testable import CcinnStarRocksKit
@testable import StarRocksKit

/// Every word completion offers, put where it would stand, in front of a `)` that fits nowhere: the parser must get past
/// the word. Nothing is executed (a syntax error stops before analysis, or the objects do not exist).
///
/// Checked on the newest release the vocabulary was written for; older ones lack some words, which is no error here.
@Suite("Completion vocabulary on StarRocks", .enabled(if: IntegrationEnvironment.isEnabled), .serialized)
struct CompletionVocabularyIntegrationTests {
    private typealias Vocabulary = StarRocksCompletionVocabulary

    /// Where the words of each list stand. A word belongs if the parser accepts it after any of the prefixes.
    static let positions: [(words: [String], after: [String])] = [
        (Vocabulary.statementStarters, [""]),
        (Vocabulary.explainable, ["EXPLAIN "]),
        (Vocabulary.showTargets, ["SHOW "]),
        (Vocabulary.createObjects, ["CREATE "]),
        (Vocabulary.alterObjects, ["ALTER "]),
        (Vocabulary.dropObjects, ["DROP "]),
        (Vocabulary.refreshObjects, ["REFRESH "]),
        (Vocabulary.cancelObjects, ["CANCEL "]),
        (Vocabulary.adminCommands, ["ADMIN "]),
        (Vocabulary.analyzeTargets, ["ANALYZE "]),
        (Vocabulary.setTargets, ["SET "]),
        (Vocabulary.killTargets, ["KILL "]),
        (Vocabulary.recoverObjects, ["RECOVER "]),
        (Vocabulary.alterTableActions, ["ALTER TABLE t "]),
        (Vocabulary.alterMaterializedViewActions, ["ALTER MATERIALIZED VIEW m "]),
        (Vocabulary.alterViewActions, ["ALTER VIEW v "]),
        (Vocabulary.alterDatabaseActions, ["ALTER DATABASE d "]),
        (Vocabulary.materializedViewRefreshOptions, ["REFRESH MATERIALIZED VIEW m "]),
        (Vocabulary.analyzeOptions, ["ANALYZE TABLE t "]),
        (Vocabulary.tableOptions, ["CREATE TABLE t (a INT) ", "CREATE TABLE t (a INT) DISTRIBUTED BY HASH (a) ", "CREATE TABLE t "]),
        (Vocabulary.materializedViewOptions, ["CREATE MATERIALIZED VIEW m ", "CREATE MATERIALIZED VIEW m DISTRIBUTED BY HASH (a) "]),
        (Vocabulary.columnAttributes, ["CREATE TABLE t (a INT "]),
        (Vocabulary.aggregateTypes, ["CREATE TABLE t (a INT "]),
        (Vocabulary.indexTypes, ["CREATE INDEX i ON t (a) USING "]),
        (Vocabulary.partitionValues, ["CREATE TABLE t (a INT) PARTITION BY RANGE (a) (PARTITION p ",
                                      "CREATE TABLE t (a INT) PARTITION BY LIST (a) (PARTITION p "]),
        (Vocabulary.dataTypes, ["SELECT CAST(a AS "]),
        (Vocabulary.selectModifiers, ["SELECT "]),
        (Vocabulary.joins, ["SELECT 1 FROM t a "]),
        (Vocabulary.joinHints.map { "[\($0)]" }, ["SELECT 1 FROM t a JOIN "]),
        (Vocabulary.afterTable, ["SELECT 1 FROM t a ", "SELECT 1 FROM t ", "SELECT 1 FROM t a JOIN u b "]),
        (Vocabulary.tableSources, ["SELECT 1 FROM t, "]),
        (Vocabulary.groupings, ["SELECT 1 FROM t a GROUP BY "]),
        (Vocabulary.setOperators, ["SELECT 1 FROM t a "]),
        (Vocabulary.sortOrders, ["SELECT 1 FROM t a ORDER BY b "]),
        (Vocabulary.operators, ["SELECT 1 FROM t a WHERE b "]),
        (Vocabulary.operands, ["SELECT 1 FROM t a WHERE "]),
        (Vocabulary.caseParts, ["SELECT CASE ", "SELECT CASE WHEN 1 ", "SELECT CASE WHEN 1 THEN 2 "]),
        (Vocabulary.windowClauses, ["SELECT sum(a) OVER (", "SELECT sum(a) OVER (ORDER BY a "]),
        (Vocabulary.windowFrame, ["SELECT sum(a) OVER (ORDER BY a ROWS BETWEEN ", "SELECT sum(a) OVER (ORDER BY a ROWS BETWEEN 1 ",
                                  "SELECT sum(a) OVER (ORDER BY a ROWS BETWEEN 1 PRECEDING ",
                                  "SELECT sum(a) OVER (ORDER BY a ROWS BETWEEN 1 PRECEDING AND "]),
        (Vocabulary.argumentModifiers, ["SELECT array_agg(a ", "SELECT group_concat(a ", "SELECT lag(a "]),
        (Vocabulary.afterCall, ["SELECT sum(a) ", "SELECT lag(a) "]),
        (Vocabulary.intervalUnits, ["SELECT now() + INTERVAL 1 "]),
        (Vocabulary.timestampUnits, ["SELECT TIMESTAMPDIFF("]),
        (Vocabulary.bareFunctions, ["SELECT "]),
        (Vocabulary.afterInsertTarget, ["INSERT INTO t "]),
        (Vocabulary.afterDeleteTarget, ["DELETE FROM t "]),
        (Vocabulary.privileges, ["GRANT "]),
        (Vocabulary.privilegeObjects, ["GRANT SELECT ON "]),
    ]

    /// What may stand between a word and the `)`: the parser reports some unfinished operators at the operator itself.
    static let operands = ["", " c", " 'x'", " ('x')", " (c)"]

    @Test(arguments: IntegrationEnvironment.targets)
    func theParserAcceptsEveryWord(target: IntegrationEnvironment.Target) async throws {
        let client = try await IntegrationEnvironment.client(target)
        defer { Task { await client.close() } }
        guard let release = client.serverInfo.releaseVersion, (release.major, release.minor) >= (4, 1) else { return }
        let session = client.openSession()
        var refused: [String] = []
        for position in Self.positions {
            for word in position.words {
                var accepted = false
                for operand in Self.operands where !accepted {
                    for prefix in position.after where !accepted {
                        accepted = try await Self.parses(prefix + word + operand, in: session)
                    }
                }
                if !accepted { refused.append((position.after.first ?? "") + word) }
            }
        }
        await session.close()
        #expect(refused.isEmpty, "\(refused)")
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
