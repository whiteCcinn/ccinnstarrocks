import Foundation
import StarRocksKit
import Testing
@testable import CcinnStarRocksKit

/// Completion of table names while they are typed: the name at the cursor, table positions, ranking and narrowing.
@Suite("Completion accuracy")
struct CompletionAccuracyTests {
    static let tables = ["users", "user_orders", "user_profile", "orders", "order_items", "status_log", "user", "order",
                         "payment_record", "audit_user_session", "2024_report", "crm_contact", "crm_pipeline"]
    static let schema = SchemaSnapshot(
        currentDatabase: "shop", databases: ["shop", "ads"],
        objectsByDatabase: ["shop": tables.map { .init(name: $0, kind: .table) }, "ads": [.init(name: "impressions", kind: .table)]])

    /// `|` marks the cursor.
    static func complete(_ textWithCursor: String, schema: SchemaSnapshot = schema) -> CompletionResult {
        let cursor = (textWithCursor as NSString).range(of: "|").location
        let text = textWithCursor.replacingOccurrences(of: "|", with: "")
        return CompletionEngine.complete(text: text, cursor: cursor, schema: schema)
    }

    static func labels(_ textWithCursor: String) -> [String] { complete(textWithCursor).items.map(\.label) }

    static func isTablePosition(_ textWithCursor: String) -> Bool {
        let result = complete(textWithCursor)
        return result.expectsObjectName && result.items.contains { $0.label == "users" }
    }

    // MARK: The name at the cursor

    @Test func aBackQuotedNameKeepsItsPrefixAndIsCompletedBackQuoted() throws {
        let result = Self.complete("SELECT * FROM `us|`")
        #expect(result.prefix == "us")
        #expect(result.replacementRange == 14..<18, "the whole name, both back-quotes included")
        let users = try #require(result.items.first { $0.label == "users" })
        #expect(users.insertText == "`users`")
        #expect(!result.items.contains { $0.label == "orders" })
    }

    @Test func anUnterminatedBackQuoteIsCompletedBackQuoted() throws {
        let result = Self.complete("SELECT * FROM `us|")
        #expect(result.prefix == "us")
        #expect(result.replacementRange == 14..<17)
        #expect(try #require(result.items.first { $0.label == "users" }).insertText == "`users`")
    }

    @Test func emptyBackQuotesListEveryTable() {
        let result = Self.complete("SELECT * FROM `|`")
        #expect(result.prefix.isEmpty)
        #expect(result.expectsObjectName)
        #expect(result.replacementRange == 14..<16)
        #expect(result.items.contains { $0.label == "orders" && $0.insertText == "`orders`" })
    }

    @Test func theWholeNameUnderTheCursorIsReplaced() {
        let result = Self.complete("SELECT * FROM us|ers WHERE id = 1")
        #expect(result.prefix == "us")
        #expect(result.replacementRange == 14..<19)
        #expect(result.items.first?.label == "user")
        #expect(!result.items.contains { $0.label == "orders" })
    }

    @Test func anAllDigitPrefixCompletesNamesOnlyWhereANameFollows() {
        #expect(Self.labels("SELECT * FROM 2024|") == ["2024_report"])
        #expect(Self.complete("SELECT * FROM 2024|").replacementRange == 14..<18)
        #expect(Self.complete("SELECT * FROM orders LIMIT 10|").items.isEmpty)
        #expect(Self.complete("SELECT * FROM orders WHERE id = 2024|").items.isEmpty)
    }

    // StarRocks reads `2024_report` as one name (DIGIT_IDENTIFIER); its lexer token is a number here.
    @Test func aNameThatStartsWithDigitsIsCompletedAsOne() {
        let result = Self.complete("SELECT * FROM 2024_r|ep")
        #expect(result.prefix == "2024_r")
        #expect(result.replacementRange == 14..<22)
        #expect(result.items.map(\.label) == ["2024_report"])
        for number in ["1e|", "1e5|", "1.5|", ".5|", "1e-3|"] {
            #expect(Self.complete("SELECT * FROM orders WHERE id = \(number)").items.isEmpty, "\(number)")
        }
    }

    @Test func noNameIsTypedInsideAVariable() {
        #expect(Self.complete("SELECT @us|").items.isEmpty)
        #expect(Self.complete("SELECT @@query_time|").items.isEmpty)
    }

    // MARK: Table positions

    @Test func everyJoinIsATablePosition() {
        for text in ["SELECT * FROM orders o LEFT SEMI JOIN us|", "SELECT * FROM orders o LEFT OUTER JOIN us|",
                     "SELECT * FROM orders o RIGHT ANTI JOIN us|", "SELECT * FROM orders o JOIN users u ON o.id = u.id JOIN us|"] {
            #expect(Self.isTablePosition(text), "\(text)")
        }
    }

    @Test func statementsThatNameATable() {
        for text in ["ANALYZE TABLE us|", "INSERT OVERWRITE us|", "SHOW PARTITIONS FROM us|", "SHOW TABLET FROM us|",
                     "ADMIN SHOW REPLICA DISTRIBUTION FROM us|", "SHOW CREATE TABLE us|", "EXPORT TABLE us|"] {
            #expect(Self.isTablePosition(text), "\(text)")
        }
        for text in ["SHOW TABLES |", "SHOW TABLES LIKE 'u%' |"] {
            #expect(!Self.isTablePosition(text), "\(text)")
        }
    }

    @Test func onNamesATableInIndexAndGrantStatements() {
        for text in ["CREATE INDEX i ON us|", "DROP INDEX i ON us|", "GRANT SELECT ON us|", "REVOKE ALL ON us|"] {
            #expect(Self.isTablePosition(text), "\(text)")
        }
        for text in ["SELECT * FROM orders o JOIN users u ON |", "CREATE VIEW v AS SELECT * FROM orders o JOIN users u ON |",
                     "CREATE TABLE t2 AS SELECT * FROM orders o JOIN order_items i ON |"] {
            #expect(!Self.complete(text).expectsObjectName, "\(text)")
        }
    }

    // Verified on 4.1.7: `EXPLAIN orders` is a syntax error, `DESC orders` is not.
    @Test func explainOffersStatementsAndDescribeTablesToo() {
        #expect(!Self.isTablePosition("EXPLAIN us|"))
        #expect(Self.labels("EXPLAIN |").contains("SELECT"))
        let labels = Self.labels("DESC |")
        #expect(labels.contains("users"))
        #expect(labels.contains("SELECT"))
        #expect(Self.labels("EXPLAIN SEL|").first == "SELECT")
        #expect(Self.labels("DESCRIBE us|").first == "user")
        #expect(!Self.isTablePosition("SELECT * FROM orders ORDER BY id DESC |"))
    }

    @Test func fromInsideExtractIsNotATablePosition() {
        for text in ["SELECT EXTRACT(YEAR FROM |", "SELECT instr(name, 'a'), EXTRACT(DAY FROM |"] {
            #expect(!Self.isTablePosition(text), "\(text)")
        }
        #expect(Self.isTablePosition("SELECT * FROM (SELECT * FROM us|"))
        #expect(Self.isTablePosition("SELECT EXTRACT(YEAR FROM created_at) FROM us|"))
        // Scope: the column inside EXTRACT is not a table.
        let lexer = SQLLexer("SELECT EXTRACT(YEAR FROM created_at) FROM orders")
        #expect(SQLTableReferences.references(tokens: lexer.tokens(), lexer: lexer).map(\.table) == ["orders"])
    }

    @Test func cteNamesAreTables() {
        #expect(Self.labels("WITH recent AS (SELECT 1 AS x) SELECT * FROM rec|").first == "recent")
        #expect(Self.labels("WITH RECURSIVE r AS (SELECT 1 AS n) SELECT * FROM |").contains("r"))
        #expect(Self.complete("WITH recent AS (SELECT 1 AS x) SELECT * FROM rec|").items.first?.detail == "CTE")
    }

    // MARK: Ranking

    @Test func prefixMatchesComeFirstShortestFirst() {
        #expect(Self.labels("SELECT * FROM us|") == ["user", "users", "user_orders", "user_profile", "audit_user_session"])
        #expect(Self.labels("SELECT * FROM ord|").prefix(4) == ["order", "orders", "order_items", "user_orders"])
    }

    @Test func scatteredLettersDoNotMatch() {
        #expect(!Self.labels("SELECT * FROM us|").contains("status_log"), "`us` inside `status` is not a match for two letters")
        #expect(Self.labels("SELECT * FROM ordit|") == ["order_items"], "letters in order from a word start still match")
        #expect(Self.labels("SELECT * FROM ecord|") == ["payment_record"], "a longer substring matches")
    }

    @Test func emptyPrefixKeepsNaturalOrder() {
        let schema = SchemaSnapshot(currentDatabase: "s", databases: ["s"],
                                    objectsByDatabase: ["s": ["t10", "t2", "t1", "a"].map { .init(name: $0, kind: .table) }])
        #expect(Self.complete("SELECT * FROM |", schema: schema).items.map(\.label) == ["a", "t1", "t2", "t10", "s"])
    }

    @Test func topKMatchesAFullSort() {
        var generator = SystemRandomNumberGenerator()
        for _ in 0..<50 {
            let values = (0..<Int.random(in: 0...300, using: &generator)).map { _ in Int.random(in: 0...60, using: &generator) }
            for k in [0, 1, 7, 200, 400] {
                #expect(TopK.select(values, count: k, by: <) == Array(values.sorted().prefix(k)))
            }
        }
    }

    @Test func rankingStaysLinear() async {
        let growth = await measureGrowth(size: 4_000, make: { count -> CompletionResult in
            let objects = (0..<count).map { SchemaSnapshot.ObjectEntry(name: "tbl_\($0 % 97)_report_\($0)", kind: .table) }
            let schema = SchemaSnapshot(currentDatabase: "big", databases: ["big"], objectsByDatabase: ["big": objects])
            return CompletionEngine.complete(text: "SELECT * FROM ", cursor: 14, schema: schema)
        }, run: { result in result.narrowed(in: "SELECT * FROM t" as NSString, cursor: 15)?.items.count ?? 0 })
        #expect(growth.isLinear, "\(growth)")
    }

    // MARK: Narrowing

    @Test func narrowingRanksTheWholePoolForTheNameAtTheCursor() throws {
        var objects = (0..<5_000).map { SchemaSnapshot.ObjectEntry(name: "tbl_\($0)", kind: .table) }
        objects.append(.init(name: "zz_last", kind: .table))
        let schema = SchemaSnapshot(currentDatabase: "big", databases: ["big"], objectsByDatabase: ["big": objects])
        let opened = CompletionEngine.complete(text: "SELECT * FROM ", cursor: 14, schema: schema)
        #expect(opened.items.count == CompletionEngine.defaultLimit)
        #expect(!opened.items.contains { $0.label == "zz_last" })
        let narrowed = try #require(opened.narrowed(in: "SELECT * FROM zz" as NSString, cursor: 16))
        #expect(narrowed.items.map(\.label) == ["zz_last"], "items beyond the first 200 are still candidates")
        #expect(narrowed.prefix == "zz")
        #expect(narrowed.replacementRange == 14..<16)
        let deeper = try #require(opened.narrowed(in: "SELECT * FROM tbl_499" as NSString, cursor: 21))
        #expect(deeper.items.first?.label == "tbl_499")
    }

    // Digits typed where a value goes are a number, also when the list was opened before them.
    @Test func narrowingKeepsDigitsANumberWhereAValueGoes() throws {
        let columns = ["col_2024", "ret_7d", "x"].enumerated().map { (offset, name) -> ColumnInfo in
            ColumnInfo(name: name, ordinal: offset + 1, dataType: "int", columnType: "int", isNullable: true, isKey: false)
        }
        let schema = SchemaSnapshot(currentDatabase: "shop", databases: ["shop"], objectsByDatabase: ["shop": [.init(name: "t", kind: .table)]],
                                    columnsByTable: [TableKey(database: "shop", table: "t"): columns])
        let opened = Self.complete("SELECT * FROM t WHERE x = |", schema: schema)
        for typed in ["20", "7", "2024", "7e", "7e2"] {
            let text = "SELECT * FROM t WHERE x = \(typed)" as NSString
            #expect(opened.narrowed(in: text, cursor: text.length)?.items.isEmpty == true, "\(typed)")
        }
        #expect(opened.narrowed(in: "SELECT * FROM t WHERE x = 7d" as NSString, cursor: 28)?.items.map(\.label) == ["ret_7d"])
        let table = Self.complete("SELECT * FROM |")
        #expect(table.narrowed(in: "SELECT * FROM 2024" as NSString, cursor: 18)?.items.map(\.label) == ["2024_report"])
    }

    @Test func aShiftedResultNarrowsInTheWholeText() throws {
        let statement = Self.complete("SELECT * FROM |")
        let prefix = "SELECT 1;\n"
        let shifted = statement.shifted(by: (prefix as NSString).length)
        #expect(shifted.replacementRange == 24..<24)
        let narrowed = try #require(shifted.narrowed(in: (prefix + "SELECT * FROM crm_p") as NSString, cursor: 29))
        #expect(narrowed.replacementRange == 24..<29)
        #expect(narrowed.items.map(\.label) == ["crm_pipeline"])
    }

    @Test func narrowingFollowsBackspaceAndEndsWithTheName() throws {
        let opened = Self.complete("SELECT * FROM crm|")
        let shorter = try #require(opened.narrowed(in: "SELECT * FROM cr" as NSString, cursor: 16))
        #expect(shorter.items.contains { $0.label == "crm_contact" })
        #expect(opened.narrowed(in: "SELECT * FROM " as NSString, cursor: 14)?.items.contains { $0.label == "orders" } == true,
                "back to an empty name where a table must follow: every table")
        #expect(opened.narrowed(in: "SELECT * FROM" as NSString, cursor: 13) == nil, "the cursor left the name")
        #expect(opened.narrowed(in: "SELECT * FROM crm " as NSString, cursor: 18) == nil, "a space ended the name")
        #expect(opened.narrowed(in: "SELECT * FROM crm." as NSString, cursor: 18) == nil, "a dot starts a member name")
    }

    @Test func narrowingReplacesTheWholeNameIncludingTheRestAfterTheCursor() throws {
        let opened = Self.complete("SELECT * FROM |")
        let narrowed = try #require(opened.narrowed(in: "SELECT * FROM crm_pcon WHERE 1" as NSString, cursor: 19))
        #expect(narrowed.prefix == "crm_p")
        #expect(narrowed.replacementRange == 14..<22)
        #expect(narrowed.items.map(\.label) == ["crm_pipeline"])
    }

    @Test func narrowingInsideBackQuotes() throws {
        let opened = Self.complete("SELECT * FROM `|`")
        let narrowed = try #require(opened.narrowed(in: "SELECT * FROM `crm_p`" as NSString, cursor: 20))
        #expect(narrowed.prefix == "crm_p")
        #expect(narrowed.replacementRange == 14..<21)
        #expect(narrowed.items.map(\.insertText) == ["`crm_pipeline`"])
        #expect(opened.narrowed(in: "SELECT * FROM crm" as NSString, cursor: 17) == nil, "the back-quote was deleted")
    }

    @Test func aPlainNameDoesNotNarrowIntoABackQuotedOne() {
        let opened = Self.complete("SELECT * FROM |")
        #expect(opened.narrowed(in: "SELECT * FROM `us" as NSString, cursor: 17) == nil, "a back-quote starts a new kind of name")
    }
}

/// Three-part names: catalog, database, table.
@Suite("Completion across catalogs")
struct CompletionCatalogTests {
    static let events = TableKey(catalog: "lake", database: "web", table: "events")
    static let schema = SchemaSnapshot(
        currentCatalog: SQLText.defaultCatalog, currentDatabase: "shop", catalogs: [SQLText.defaultCatalog, "lake", "hive"],
        databasesByCatalog: [SQLText.defaultCatalog: ["shop"], "lake": ["web", "crm"]],
        indexes: [
            DatabasePath(database: "shop"): SchemaIndex(database: "shop", objects: [.init(name: "orders", kind: .table)]),
            DatabasePath(catalog: "lake", database: "web"): SchemaIndex(catalog: "lake", database: "web", objects: [
                .init(name: "events", kind: .externalTable), .init(name: "pages", kind: .externalTable)]),
        ],
        columnsByTable: [events: [ColumnInfo(name: "event_time", ordinal: 1, dataType: "datetime", columnType: "datetime",
                                             isNullable: true, isKey: false)]],
        relationshipsByTable: [:])

    private func complete(_ text: String, schema: SchemaSnapshot = schema) -> CompletionResult {
        CompletionAccuracyTests.complete(text, schema: schema)
    }

    @Test func databasesOfAnotherCatalog() {
        #expect(complete("SELECT * FROM lake.|").items.map(\.label) == ["crm", "web"])
        #expect(complete("SELECT * FROM LAKE.we|").items.map(\.label) == ["web"])
        #expect(complete("SELECT * FROM default_catalog.|").items.map(\.label) == ["shop"])
    }

    @Test func aCatalogWhoseDatabasesAreUnknownIsReported() {
        let result = complete("SELECT * FROM hive.|")
        #expect(result.items.isEmpty)
        #expect(result.missingCatalogs == ["hive"])
        #expect(result.needsMoreSchema)
        #expect(complete("SELECT * FROM lake.|").missingCatalogs.isEmpty)
    }

    @Test func aTableOfTheCurrentDatabaseWinsOverACatalogOfItsName() {
        var schema = Self.schema
        schema.indexes[DatabasePath(database: "shop")] = SchemaIndex(database: "shop", objects: [.init(name: "lake", kind: .table)])
        #expect(complete("SELECT lake.| FROM lake", schema: schema).missingColumns == [TableKey(database: "shop", table: "lake")])
        #expect(complete("SELECT * FROM lake.web.|", schema: schema).items.map(\.label) == ["events", "pages"])
    }

    @Test func catalogsAreOfferedWhereATableFollows() throws {
        let items = complete("SELECT * FROM |").items
        #expect(items.map(\.label) == ["orders", "shop", "default_catalog", "hive", "lake"])
        let lake = try #require(items.last)
        #expect(lake.kind == .catalog)
        #expect(lake.insertText == "lake.")
        #expect(lake.continues)
        #expect(complete("SELECT * FROM la|").items.first?.label == "lake")
        #expect(complete("SELECT * FROM `la|`").items.first?.insertText == "`lake`.")
        for text in ["INSERT INTO |", "DESC |", "SELECT * FROM orders JOIN |", "SHOW PARTITIONS FROM |", "CREATE TABLE |", "USE |"] {
            #expect(complete(text).items.contains { $0.label == "lake" && $0.insertText == "lake." }, "\(text)")
        }
    }

    @Test func databasesOfACatalogGoInWithTheirDotWhereATableFollows() {
        let web = complete("SELECT * FROM lake.we|").items.first
        #expect(web?.insertText == "web.")
        #expect(web?.continues == true)
        #expect(complete("CREATE TABLE lake.we|").items.first?.insertText == "web.")
        #expect(complete("USE lake.we|").items.first?.insertText == "web")
        #expect(complete("SHOW TABLES FROM lake.we|").items.first?.insertText == "web")
        #expect(complete("SELECT lake.we|").items.first?.insertText == "web.")
        #expect(complete("SELECT lake.web.ev|").items.first?.label == "events")
    }

    @Test func catalogsByTheirName() {
        #expect(complete("SET CATALOG |").items.map(\.insertText) == ["default_catalog", "hive", "lake"])
        #expect(complete("SET CATALOG |").expectsObjectName)
        #expect(complete("DROP CATALOG la|").items.first?.insertText == "lake")
        #expect(complete("SHOW DATABASES FROM la|").items.first?.insertText == "lake")
        #expect(complete("CREATE DATABASE la|").items.first?.insertText == "lake.")
    }

    @Test func tablesOfOtherCatalogsAreFoundWithoutTheirNames() {
        let items = complete("SELECT * FROM pag|").items
        #expect(items.map(\.label) == ["lake.web.pages"])
        #expect(items.first?.insertText == "lake.web.pages")
        #expect(items.first?.matchedRanges == [9..<12])
        #expect(!complete("SELECT * FROM pa|").items.contains { $0.label == "lake.web.pages" }, "only once a few letters say so")
    }

    @Test func aDatabaseAndACatalogOfOneName() {
        var schema = Self.schema
        schema.databasesByCatalog[SQLText.defaultCatalog] = ["shop", "lake"]
        schema.indexes[DatabasePath(database: "lake")] = SchemaIndex(database: "lake", objects: [.init(name: "boats", kind: .table)])
        #expect(complete("SELECT * FROM lake.|", schema: schema).items.map(\.label) == ["boats", "crm", "web"], "its tables, and the catalog's databases")
        #expect(complete("SELECT * FROM lake.web.|", schema: schema).items.map(\.label) == ["events", "pages"])
    }

    @Test func relatedTablesOfAnotherCatalogJoinByTheirWholeName() {
        var schema = Self.schema
        let relationship = SchemaRelationship(from: Self.events, fromColumns: ["order_id"], to: TableKey(database: "shop", table: "orders"),
                                              toColumns: ["id"], confidence: 100)
        schema.relationshipsByTable = [Self.events: [relationship], TableKey(database: "shop", table: "orders"): [relationship]]
        let joins = complete("SELECT * FROM orders o JOIN |", schema: schema).items.filter { $0.kind == .snippet }
        #expect(joins.map(\.insertText) == ["lake.web.events e ON e.order_id = o.id"])
        #expect(complete("SELECT * FROM orders o JOIN eve|", schema: schema).items.first?.matchedRanges == [9..<12])
    }

    /// The session is in `lake`: the internal catalog is written out.
    @Test func tablesOfTheInternalCatalogAreQualifiedFromAnother() {
        var schema = Self.schema
        schema.currentCatalog = "lake"
        schema.currentDatabase = "web"
        #expect(complete("SELECT * FROM ord|", schema: schema).items.first?.insertText == "default_catalog.shop.orders")
        #expect(complete("SELECT * FROM |", schema: schema).items.map(\.label) == ["events", "pages", "crm", "web", "default_catalog", "hive", "lake"])
    }

    @Test func tablesOfADatabaseOfAnotherCatalog() {
        let result = complete("SELECT * FROM lake.web.|")
        #expect(result.items.map(\.label) == ["events", "pages"])
        #expect(result.items.allSatisfy { $0.kind == .externalTable })
        #expect(complete("SELECT * FROM lake.crm.|").missingDatabases == [DatabasePath(catalog: "lake", database: "crm")])
    }

    @Test func columnsOfThreePartNames() {
        #expect(complete("SELECT e.| FROM lake.web.events e").items.map(\.label) == ["event_time"])
        #expect(complete("SELECT ev| FROM lake.web.events").items.first?.label == "event_time")
        #expect(complete("SELECT lake.web.events.| FROM lake.web.events").items.map(\.label) == ["event_time"])
        let missing = complete("SELECT | FROM lake.web.pages p JOIN orders o")
        #expect(Set(missing.missingColumns) == [TableKey(catalog: "lake", database: "web", table: "pages"),
                                                TableKey(database: "shop", table: "orders")])
    }

    // A session in `lake` (`SET CATALOG lake; USE web`): one-part names are lake's.
    @Test func namesResolveInTheCurrentCatalog() {
        var schema = Self.schema
        schema.currentCatalog = "lake"
        schema.currentDatabase = "web"
        #expect(complete("SELECT * FROM ev|", schema: schema).items.map(\.label) == ["events"])
        #expect(complete("SELECT e.| FROM events e", schema: schema).items.map(\.label) == ["event_time"])
        #expect(complete("SELECT | FROM pages", schema: schema).missingColumns == [TableKey(catalog: "lake", database: "web", table: "pages")])
        #expect(complete("SELECT * FROM crm.|", schema: schema).missingDatabases == [DatabasePath(catalog: "lake", database: "crm")])
        #expect(complete("SELECT * FROM default_catalog.shop.|", schema: schema).items.map(\.label) == ["orders"])
    }

    @Test func keysNameTheirCatalogOnlyWhenItIsNotTheInternalOne() {
        #expect(TableKey(database: "Shop", table: "Orders").description == "shop.orders")
        #expect(TableKey(database: "shop", table: "orders") == TableKey(catalog: "DEFAULT_CATALOG", database: "shop", table: "ORDERS"))
        #expect(Self.events.description == "lake.web.events")
        #expect(Self.events != TableKey(database: "web", table: "events"))
        #expect(Self.events.databasePath == DatabasePath(catalog: "lake", database: "web"))
    }
}
