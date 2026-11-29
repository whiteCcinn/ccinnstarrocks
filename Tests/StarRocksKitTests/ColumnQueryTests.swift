import Foundation
import Testing
@testable import StarRocksKit

/// `columnsByTable` asked for more tables than one IN list holds: 1.5 dropped every table after the first hundred.
@Suite("Column queries")
struct ColumnQueryTests {
    @Test func everyTableAskedForIsQueriedInBatches() {
        let tables = (0..<450).map { "t\($0)" }
        let queries = StarRocksClient.columnQueries(database: "shop", tables: tables)
        #expect(queries.count == 3)
        for query in queries { #expect(query.components(separatedBy: "'t").count - 1 <= StarRocksClient.columnQueryBatch) }
        let named = queries.flatMap { (query: String) -> [String] in tables.filter { query.contains("'\($0)'") } }
        #expect(Set(named) == Set(tables), "no table is left out")
    }

    @Test func aWholeDatabaseIsOneQueryAndNoTablesNone() {
        #expect(StarRocksClient.columnQueries(database: "shop", tables: nil).count == 1)
        #expect(StarRocksClient.columnQueries(database: "shop", tables: []).isEmpty)
    }
}
