import Foundation
import Testing
@testable import CcinnStarRocksKit

/// The words completion may offer. Whether the server accepts them is checked against live clusters by the integration
/// test "Completion vocabulary".
@Suite("Completion vocabulary")
struct CompletionVocabularyTests {
    private typealias Vocabulary = StarRocksCompletionVocabulary

    @Test func everyListHoldsDistinctWords() {
        for (name, words) in Vocabulary.lists {
            #expect(!words.isEmpty, "\(name)")
            #expect(Set(words).count == words.count, "\(name) lists a word twice")
            for word in words {
                #expect(word == word.trimmingCharacters(in: .whitespaces), "\(name): \(word)")
                #expect(!word.contains("  "), "\(name): \(word)")
            }
        }
    }

    @Test func keywordsAreUpperCase() {
        for (name, words) in Vocabulary.lists {
            #expect(words.allSatisfy { $0 == $0.uppercased() }, "\(name)")
        }
    }

    @Test func propertyNamesAreLowerCase() {
        for names in [Vocabulary.tableProperties, Vocabulary.materializedViewProperties] {
            #expect(Set(names).count == names.count)
            #expect(names.allSatisfy { $0 == $0.lowercased() && !$0.contains(" ") })
        }
    }

    @Test func theWordsTheBriefNamesAreThere() {
        for target in ["LOAD", "ROUTINE LOAD", "MATERIALIZED VIEWS", "PARTITIONS FROM", "TABLET FROM", "BACKENDS", "FRONTENDS", "CATALOGS",
                       "RESOURCE GROUPS"] {
            #expect(Vocabulary.showTargets.contains(target), "\(target)")
        }
        for join in ["LEFT SEMI JOIN", "RIGHT ANTI JOIN", "FULL OUTER JOIN", "CROSS JOIN", "ASOF JOIN"] {
            #expect(Vocabulary.joins.contains(join), "\(join)")
        }
        for type in ["LARGEINT", "HLL", "BITMAP", "PERCENTILE", "ARRAY", "MAP", "STRUCT", "JSON", "VARIANT"] {
            #expect(Vocabulary.dataTypes.contains(type), "\(type)")
        }
        #expect(Vocabulary.joinHints == ["BROADCAST", "SHUFFLE", "BUCKET", "COLOCATE"])
        #expect(Vocabulary.windowFrame.contains("UNBOUNDED PRECEDING"))
        #expect(Vocabulary.aggregateTypes.contains("REPLACE_IF_NOT_NULL"))
        #expect(Vocabulary.tableProperties.contains("foreign_key_constraints"))
    }

    // StarRocks 4.1 has no such grammar: offering it would write statements that do not parse.
    @Test func wordsOfOtherDialectsAreNotOffered() {
        let words = Set(Vocabulary.lists.flatMap(\.words))
        for word in ["NATURAL JOIN", "STRAIGHT_JOIN", "ILIKE", "XOR", "GROUPS", "WITHIN GROUP", "TRY_CAST", "MEDIUMINT", "ON DUPLICATE KEY UPDATE"] {
            #expect(!words.contains(word), "\(word)")
        }
        #expect(!Vocabulary.dataTypes.contains("TIMESTAMP"), "DATETIME is StarRocks' name for it")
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
        #expect(Vocabulary.bareFunctions.contains("CURRENT_TIMESTAMP"))
    }

    // `text`, `json`, `read`, `check` are reserved words of StarRocks: as column names they must be back-quoted.
    @Test func reservedWordsAreBackQuoted() {
        for name in ["text", "json", "read", "check", "groups", "schema", "Order", "lag", "dual", "optimize"] {
            #expect(CompletionEngine.quoteIfNeeded(name) == "`\(name)`", "\(name)")
        }
        for name in ["status", "date", "user", "type", "name", "event", "day", "comment", "value"] {
            #expect(CompletionEngine.quoteIfNeeded(name) == name, "\(name)")
        }
        #expect(Vocabulary.reservedWords.isSuperset(of: SQLKeywords.reserved))
    }
}
