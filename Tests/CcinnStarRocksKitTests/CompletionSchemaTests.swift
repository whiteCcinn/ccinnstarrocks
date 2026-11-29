import Foundation
import Testing
@testable import CcinnStarRocksKit

/// What the completion schema cache drops or reloads.
@Suite("Completion schema cache")
struct CompletionSchemaTests {
    private func change(_ sql: String, catalog: String = "default_catalog", database: String?) -> SchemaChange {
        SchemaChange(sql: sql, currentCatalog: catalog, currentDatabase: database)
    }

    @Test func ddlNamesTheCurrentDatabaseAndItsTable() {
        let change = change("ALTER TABLE orders ADD COLUMN paid_at DATETIME", database: "shop")
        #expect(change.databases.contains(DatabasePath(database: "shop")))
        #expect(change.tables.contains(TableKey(database: "shop", table: "orders")))
    }

    @Test func ddlNamesEveryQualifiedDatabase() {
        let create = change("CREATE TABLE ads.clicks (id BIGINT) PRIMARY KEY (id)", database: "shop")
        #expect(create.databases.isSuperset(of: [DatabasePath(database: "shop"), DatabasePath(database: "ads")]))
        #expect(create.tables.contains(TableKey(database: "ads", table: "clicks")))
        let swap = change("ALTER TABLE orders SWAP WITH archive.orders_2025", database: "shop")
        #expect(swap.databases.isSuperset(of: [DatabasePath(database: "shop"), DatabasePath(database: "archive")]))
        #expect(swap.tables.isSuperset(of: [TableKey(database: "shop", table: "orders"), TableKey(database: "archive", table: "orders_2025")]))
    }

    @Test func ddlNamesThreePartTables() {
        let change = change("CREATE TABLE lake.web.events (id BIGINT)", database: "shop")
        #expect(change.databases.contains(DatabasePath(catalog: "lake", database: "web")))
        #expect(change.tables.contains(TableKey(catalog: "lake", database: "web", table: "events")))
    }

    @Test func namesResolveInTheSessionsCatalog() {
        let change = change("DROP TABLE web.events", catalog: "lake", database: "crm")
        #expect(change.databases == [DatabasePath(catalog: "lake", database: "crm"), DatabasePath(catalog: "lake", database: "web")])
        #expect(change.tables == [TableKey(catalog: "lake", database: "web", table: "events")])
    }

    @Test func backQuotedNamesAreUnquoted() {
        let change = change("DROP TABLE `my db`.`order`", database: nil)
        #expect(change.databases == [DatabasePath(database: "my db")])
        #expect(change.tables == [TableKey(database: "my db", table: "order")])
    }

    @Test func withoutACurrentDatabaseOnlyQualifiedNamesCount() {
        let change = change("ALTER TABLE orders ADD INDEX (city)", database: nil)
        #expect(change.databases.isEmpty)
        #expect(change.tables.isEmpty)
    }

    @Test func databaseDdlChangesTheDatabaseList() {
        for sql in ["CREATE DATABASE crm", "create schema if not exists crm", "DROP DATABASE crm", "DROP SCHEMA IF EXISTS `crm`",
                    "/* setup */ CREATE DATABASE crm", "CREATE DATABASE lake.crm", "ALTER DATABASE crm RENAME crm_old", "RECOVER DATABASE crm"] {
            #expect(change(sql, database: "shop").changesDatabaseList, "\(sql)")
        }
        for sql in ["CREATE TABLE crm (id INT)", "ALTER TABLE t ADD COLUMN database_name STRING", "DROP TABLE schema_log",
                    "ALTER DATABASE crm SET DATA QUOTA 10GB"] {
            #expect(!change(sql, database: "shop").changesDatabaseList, "\(sql)")
        }
    }

    // Run from another database: the one created, altered or dropped is what changed.
    @Test func databaseDdlNamesItsDatabase() {
        for sql in ["CREATE DATABASE zoo", "CREATE DATABASE IF NOT EXISTS `zoo` PROPERTIES ('a' = 'b')", "DROP DATABASE zoo FORCE", "drop schema if exists zoo",
                    "ALTER DATABASE zoo SET DATA QUOTA 10GB", "ALTER DATABASE `zoo` RENAME park", "RECOVER DATABASE zoo"] {
            #expect(change(sql, database: "shop").databases.contains(DatabasePath(database: "zoo")), "\(sql)")
        }
        #expect(change("CREATE DATABASE", database: "shop").databases == [DatabasePath(database: "shop")])
        #expect(change("CREATE DATABASE zoo", catalog: "lake", database: "shop").databases.contains(DatabasePath(catalog: "lake", database: "zoo")))
        #expect(change("DROP DATABASE lake.zoo", database: "shop").databases.contains(DatabasePath(catalog: "lake", database: "zoo")))
    }

    @Test func onlyADroppedDatabaseIsGone() {
        #expect(change("DROP DATABASE IF EXISTS `My zoo`", database: "shop").droppedDatabase == ServerDatabase(name: "My zoo"))
        #expect(change("/* x */ DROP SCHEMA zoo", database: nil).droppedDatabase == ServerDatabase(name: "zoo"))
        #expect(change("DROP DATABASE zoo", catalog: "lake", database: nil).droppedDatabase == ServerDatabase(catalog: "lake", name: "zoo"))
        #expect(change("DROP DATABASE lake.zoo", database: nil).droppedDatabase == ServerDatabase(catalog: "lake", name: "zoo"))
        for sql in ["CREATE DATABASE zoo", "DROP TABLE zoo", "DROP DATABASE", "ALTER DATABASE zoo SET DATA QUOTA 10GB", "DROP VIEW schema_log", "DROP DATABASE `"] {
            #expect(change(sql, database: "shop").droppedDatabase == nil, "\(sql)")
        }
    }

    @Test func catalogDdlChangesTheCatalogList() {
        for sql in ["CREATE EXTERNAL CATALOG lake PROPERTIES ('type' = 'iceberg')", "DROP CATALOG lake", "drop catalog if exists lake"] {
            #expect(change(sql, database: "shop").changesCatalogList, "\(sql)")
        }
        for sql in ["CREATE EXTERNAL TABLE t (id INT)", "SET CATALOG lake", "REFRESH EXTERNAL TABLE lake.web.events"] {
            #expect(!change(sql, database: "shop").changesCatalogList, "\(sql)")
        }
    }

    @Test func cachedSchemaAgesAndFailedLoadsBackOff() {
        let now = Date()
        #expect(!SchemaCachePolicy.isStale(loadedAt: now.addingTimeInterval(-60), now: now))
        #expect(SchemaCachePolicy.isStale(loadedAt: now.addingTimeInterval(-SchemaCachePolicy.maxAge - 1), now: now))
        #expect(SchemaCachePolicy.mayRetry(failedAt: nil, now: now))
        #expect(!SchemaCachePolicy.mayRetry(failedAt: now.addingTimeInterval(-5), now: now))
        #expect(SchemaCachePolicy.mayRetry(failedAt: now.addingTimeInterval(-SchemaCachePolicy.failureBackoff - 1), now: now))
    }
}
