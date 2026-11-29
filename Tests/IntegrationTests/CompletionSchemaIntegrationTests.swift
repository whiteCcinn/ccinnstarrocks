import Foundation
import Testing
@testable import CcinnStarRocksKit
@testable import StarRocksKit

/// The metadata completion loads, from live clusters: objects that only exist for the test, in a database of their own.
@Suite("Completion schema on StarRocks", .enabled(if: IntegrationEnvironment.isEnabled), .serialized)
struct CompletionSchemaIntegrationTests {
    private static let database = "Ccinn_Completion"

    private static func withSchema(_ target: IntegrationEnvironment.Target, _ body: (StarRocksClient) async throws -> Void) async throws {
        let client = try await IntegrationEnvironment.client(target)
        let name = SQLText.quoteIdentifier(database)
        _ = try await client.execute("DROP DATABASE IF EXISTS \(name) FORCE")
        _ = try await client.execute("CREATE DATABASE \(name)")
        _ = try await client.execute("""
            CREATE TABLE \(name).Customers (id BIGINT, `text` STRING) UNIQUE KEY (id) DISTRIBUTED BY HASH (id) BUCKETS 1 \
            PROPERTIES ("replication_num" = "1")
            """)
        _ = try await client.execute("""
            CREATE TABLE \(name).orders (id BIGINT, customer_id BIGINT, total DECIMAL(10, 2)) DUPLICATE KEY (id) DISTRIBUTED BY HASH (id) BUCKETS 1 \
            PROPERTIES ("replication_num" = "1", "foreign_key_constraints" = "(customer_id) REFERENCES Customers (id)")
            """)
        for index in 0..<10 { _ = try await client.execute("CREATE VIEW \(name).v\(index) AS SELECT id, total FROM \(name).orders") }
        do {
            try await body(client)
        } catch {
            _ = try? await client.execute("DROP DATABASE IF EXISTS \(name) FORCE")
            await client.close()
            throw error
        }
        _ = try await client.execute("DROP DATABASE IF EXISTS \(name) FORCE")
        await client.close()
    }

    @Test(arguments: IntegrationEnvironment.targets)
    func columnsAreTheSameHoweverTheyAreRead(target: IntegrationEnvironment.Target) async throws {
        try await Self.withSchema(target) { client in
            let whole = try await client.columnsByTable(database: Self.database)
            #expect(whole["Customers"]?.map(\.name) == ["id", "text"])
            #expect(whole.count == 12)
            let one = try await client.columnsByTable(database: Self.database, tables: ["Customers"])
            #expect(one == ["Customers": whole["Customers"] ?? []])
            let many = try await client.columnsByTable(database: Self.database, tables: Array(whole.keys))
            #expect(many == whole, "more tables than are asked for one by one")
            let described = try await client.describedColumns(catalog: SQLText.defaultCatalog, database: Self.database, table: "Customers")
            #expect(described.map(\.name) == ["id", "text"])
        }
    }

    // What 1.5 sent: the lower-cased key. StarRocks compares names exactly.
    @Test(arguments: IntegrationEnvironment.targets)
    func lowerCasedNamesFindNothing(target: IntegrationEnvironment.Target) async throws {
        try await Self.withSchema(target) { client in
            let table = try await client.columnsByTable(database: Self.database, tables: ["customers"])
            let database = try await client.columnsByTable(database: Self.database.lowercased(), tables: ["Customers"])
            #expect(table.isEmpty && database.isEmpty)
        }
    }

    @Test(arguments: IntegrationEnvironment.targets)
    func declaredConstraintsComeWithTheObjectList(target: IntegrationEnvironment.Target) async throws {
        try await Self.withSchema(target) { client in
            let objects = try await client.objects(database: Self.database)
            let declared = SchemaRelationships.declared(objects)
            #expect(declared == [SchemaRelationship(from: TableKey(database: Self.database, table: "orders"), fromColumns: ["customer_id"],
                                                    to: TableKey(database: Self.database, table: "Customers"), toColumns: ["id"], confidence: 100)])
        }
    }
}
