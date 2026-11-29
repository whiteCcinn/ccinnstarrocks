import Foundation
import Testing
@testable import StarRocksKit

/// `columnsByTable` asked for more tables than one IN list held: 1.5 dropped every table after the first hundred.
@Suite("Column queries")
struct ColumnQueryTests {
    private func named(in queries: [String], of tables: [String]) -> Set<String> {
        Set(queries.flatMap { (query: String) -> [String] in tables.filter { query.contains("'\($0)'") } })
    }

    @Test func everyTableAskedForIsQueried() {
        let tables = (0..<5_000).map { "t\($0)" }
        let queries = StarRocksClient.columnQueries(database: "shop", tables: tables)
        #expect(queries.count == 3)
        for query in queries { #expect(query.components(separatedBy: "'t").count - 1 <= StarRocksClient.columnQueryBatch) }
        let asked = Set(queries.flatMap { $0.components(separatedBy: "'").filter { $0.hasPrefix("t") } })
        #expect(asked == Set(tables), "no table is left out")
    }

    // One name is pushed down to the table; two names cost a scan of the whole database.
    @Test func aFewTablesAreAskedForOneByOne() {
        let tables = (0..<StarRocksClient.singleColumnQueries).map { "t\($0)" }
        let queries = StarRocksClient.columnQueries(database: "shop", tables: tables)
        #expect(queries.count == tables.count)
        #expect(queries.allSatisfy { !$0.contains(" IN (") })
        #expect(named(in: queries, of: tables) == Set(tables))
        #expect(StarRocksClient.columnQueries(database: "shop", tables: tables + ["more"]).count == 1)
    }

    @Test func aWholeDatabaseIsOneQueryAndNoTablesNone() {
        #expect(StarRocksClient.columnQueries(database: "shop", tables: nil).count == 1)
        #expect(StarRocksClient.columnQueries(database: "shop", tables: []).isEmpty)
    }

    @Test func namesAreLiterals() {
        let query = StarRocksClient.columnQueries(database: "o'hara", tables: ["it's"]).first ?? ""
        #expect(query.contains("TABLE_SCHEMA = 'o''hara'") && query.contains("TABLE_NAME = 'it''s'"))
    }
}
