import Foundation
import Testing
@testable import CcinnStarRocksKit

/// The words of the dialect. Whether the server accepts those that are offered is checked against a live cluster by the
/// integration test "Completion keywords".
@Suite("Completion keywords")
struct CompletionKeywordsTests {
    private typealias Keywords = CompletionKeywords

    /// The lists a position offers.
    private static let lists: [String: [String]] = [
        "statements": Keywords.statementStarters, "shows": Keywords.showTargets.texts, "creates": Keywords.createObjects.texts,
        "alters": Keywords.alterObjects.texts, "drops": Keywords.dropObjects.texts, "alter table": Keywords.alterTableActions.texts,
        "table options": Keywords.tableOptions.texts, "view options": Keywords.materializedViewOptions.texts,
        "attributes": Keywords.columnAttributes.phrases.texts, "types": Keywords.dataTypes, "casts": Keywords.castTypes, "units": Keywords.intervalUnits,
        "joins": Keywords.joinPhrases, "join hints": Keywords.joinHints, "comparisons": Keywords.comparisons, "conditions": Keywords.predicateStarters,
        "values": Keywords.valueStarters, "after an output": Keywords.afterOutput, "after a table": Keywords.afterSource,
        "after WHERE": Keywords.afterWhere, "frames": Keywords.windowFrames.texts, "privileges": Keywords.privileges.texts,
        "privilege objects": Keywords.privilegeObjects.texts, "sets": Keywords.setScopes.texts, "cancels": Keywords.cancelTargets.texts,
        "refreshes": Keywords.refreshOptions.phrases.texts, "admin": Keywords.adminCommands.texts,
    ]

    @Test func everyListHoldsDistinctUpperCasePhrases() {
        for (name, phrases) in Self.lists {
            #expect(!phrases.isEmpty, "\(name)")
            #expect(Set(phrases).count == phrases.count, "\(name) lists a phrase twice")
            for phrase in phrases {
                let tidy: String = CompletionKeywords.list(phrase).joined()
                #expect(phrase == tidy && phrase == phrase.uppercased(), "\(name): \(phrase)")
            }
        }
    }

    @Test func propertyNamesAreLowerCase() {
        for names in [Keywords.tableProperties, Keywords.materializedViewProperties] {
            #expect(Set(names).count == names.count)
            #expect(names.allSatisfy { $0 == $0.lowercased() && !$0.contains(" ") })
        }
    }

    @Test func whatStarRocksHasBeyondMySQLIsThere() {
        for target in ["LOAD", "ROUTINE LOAD", "MATERIALIZED VIEWS", "PARTITIONS FROM", "TABLET FROM", "BACKENDS", "FRONTENDS", "CATALOGS",
                       "RESOURCE GROUPS"] {
            #expect(Keywords.showTargets.texts.contains(target), "\(target)")
        }
        for join in ["LEFT SEMI JOIN", "RIGHT ANTI JOIN", "FULL OUTER JOIN", "CROSS JOIN", "ASOF JOIN", "NULL AWARE LEFT ANTI JOIN"] {
            #expect(Keywords.joins.texts.contains(join), "\(join)")
        }
        for type in ["LARGEINT", "HLL", "BITMAP", "PERCENTILE", "ARRAY", "MAP", "STRUCT", "JSON", "VARIANT"] {
            #expect(Keywords.dataTypes.contains(type), "\(type)")
        }
        #expect(Keywords.joinHints == ["BROADCAST", "SHUFFLE", "BUCKET", "COLOCATE"])
        #expect(Keywords.columnAttributes.phrases.texts.contains("REPLACE_IF_NOT_NULL"))
        #expect(Keywords.tableProperties.contains("foreign_key_constraints"))
    }

    // StarRocks 4.1 has no such grammar: offering it would write statements that do not parse.
    @Test func wordsOfOtherDialectsAreNotOffered() {
        let phrases = Set(Self.lists.values.joined())
        for phrase in ["NATURAL JOIN", "STRAIGHT_JOIN", "ILIKE", "XOR", "GROUPS", "WITHIN GROUP", "TRY_CAST", "MEDIUMINT", "WITH ROLLUP",
                       "ON DUPLICATE KEY UPDATE", "FORCE INDEX", "FOR UPDATE", "WINDOW", "REPLACE INTO", "UNSIGNED", "ANY", "IS TRUE"] {
            #expect(!phrases.contains(phrase), "\(phrase)")
        }
        #expect(!Keywords.dataTypes.contains("TIMESTAMP"), "DATETIME is StarRocks' name for it")
    }

    @Test func everyPhraseOfAGrammarStartsWithOneOfItsStarts() {
        let phrases = KeywordPhrases("A B,  C   D , E")
        #expect(phrases.texts == ["A B", "C D", "E"])
        #expect(phrases.words == [["A", "B"], ["C", "D"], ["E"]])
        #expect(phrases.starts == ["A", "C", "E"])
    }

    @Test func clausesHaveAnOrder() {
        let stages = KeywordStages("A | B, C D | E")
        #expect(stages.phrases.texts == ["A", "B", "C D", "E"])
        #expect(stages.after("A") == ["B", "C D", "E"])
        #expect(stages.after("C D") == ["E"])
        #expect(stages.after("E").isEmpty)
        #expect(stages.after("X") == stages.phrases.texts)
    }

    /// Every clause of CREATE TABLE has its place in the order.
    @Test func tableOptionsAreStaged() {
        for option in Keywords.tableOptions.texts where option != "AS" {
            let after = Keywords.options(after: option, read: [option], of: .table)
            #expect(!after.contains(option), "\(option) twice")
            #expect(after.contains("AS"), "\(option)")
        }
        #expect(Keywords.options(after: "DISTRIBUTED BY HASH", read: [], of: .table).first == "BUCKETS")
        #expect(!Keywords.options(after: "PRIMARY KEY", read: [], of: .table).contains("BUCKETS"))
    }

    @Test func theKindOfAnObject() {
        #expect(Keywords.kind(of: "OR REPLACE VIEW") == "VIEW")
        #expect(Keywords.kind(of: "EXTERNAL CATALOG IF NOT EXISTS") == "CATALOG")
        #expect(Keywords.kind(of: "MATERIALIZED VIEW IF EXISTS") == "MATERIALIZED VIEW")
        #expect(Keywords.kind(of: "TABLE FUNCTION") == "FUNCTION")
        #expect(Keywords.kind(of: "TABLE") == "TABLE")
    }

    @Test func functionsAreReviewedBuiltIns() {
        // `files` reads object storage, which AI queries may not; it is offered to the user all the same.
        for function in SQLFunctions.all where function.name != "files" {
            #expect(ReviewedFunctions.names.contains(function.name), "\(function.name) is no built-in function of 3.3 or 4.1")
        }
        #expect(SQLFunctions.names.count == SQLFunctions.all.count, "a function is listed twice")
        #expect(SQLFunctions.all.count > 300)
        for category in SQLFunction.Category.allCases {
            #expect(SQLFunctions.all.contains { $0.category == category }, "\(category)")
        }
    }

    @Test func functionsWithoutArgumentsAreKnown() throws {
        func function(_ name: String) throws -> SQLFunction { try #require(SQLFunctions.all.first { $0.name == name }) }
        for name in ["now", "row_number", "uuid", "current_version", "pi"] { #expect(try function(name).takesNoArguments, "\(name)") }
        for name in ["sum", "lag", "date_trunc", "unix_timestamp"] { #expect(try !function(name).takesNoArguments, "\(name)") }
    }

    /// The words the grammar knows as aggregates and window functions are functions.
    @Test func theGrammarsFunctionsExist() {
        let names = Set(SQLFunctions.names.map { $0.uppercased() })
        for word in Keywords.windowFunctions { #expect(names.contains(word), "\(word)") }
        for word in Keywords.callFollowers.keys where word != "CAST" && word != "EXTRACT" { #expect(names.contains(word), "\(word)") }
        for word in ["SUM", "COUNT", "ARRAY_AGG", "BITMAP_UNION", "MAX_BY"] {
            #expect(Keywords.aggregates.contains(word) && names.contains(word), "\(word)")
        }
    }

    // `text`, `json`, `read`, `check` are reserved words of StarRocks: as column names they must be back-quoted.
    @Test func reservedWordsAreBackQuoted() {
        for name in ["text", "json", "read", "check", "groups", "schema", "Order", "lag", "dual", "optimize"] {
            #expect(CompletionEngine.quoteIfNeeded(name) == "`\(name)`", "\(name)")
        }
        for name in ["status", "date", "user", "type", "name", "event", "day", "comment", "value"] {
            #expect(CompletionEngine.quoteIfNeeded(name) == name, "\(name)")
        }
        #expect(Keywords.quotedNames.isSuperset(of: SQLKeywords.reserved))
    }

    @Test func noWordIsLongerThanTheReaderLooks() {
        let words = Keywords.reserved.union(Keywords.endsAlias).union(Keywords.aggregates).union(Keywords.typeWords)
        for word in words.union(Keywords.queryClauses) { #expect(word.utf16.count <= Keywords.longestWord, "\(word)") }
    }
}
