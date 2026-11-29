import Foundation
import StarRocksKit
import Testing
@testable import CcinnStarRocksKit

private func column(_ name: String, _ ordinal: Int = 1) -> ColumnInfo {
    ColumnInfo(name: name, ordinal: ordinal, dataType: "int", columnType: "int", isNullable: true, isKey: false)
}

private func key(_ table: String, in database: String = "shop") -> TableKey { TableKey(database: database, table: table) }

private let start = Date(timeIntervalSince1970: 1_800_000_000)

@Suite("Completion column cache")
struct SchemaColumnCacheTests {
    @Test func storesWhatWasFoundAndRemembersWhatWasNot() {
        var cache = SchemaColumnCache()
        let changed = cache.store([key("orders"): [column("id")]], asked: [key("orders"), key("gone")], startedAt: cache.epoch, now: start)
        #expect(changed)
        #expect(cache.columns[key("orders")]?.map(\.name) == ["id"])
        #expect(!cache.needsLoad(key("orders"), now: start))
        #expect(!cache.needsLoad(key("gone"), now: start.addingTimeInterval(5)), "a missing table is left alone for a while")
        #expect(cache.needsLoad(key("gone"), now: start.addingTimeInterval(SchemaCachePolicy.failureBackoff + 1)))
        #expect(cache.needsLoad(key("customers"), now: start))
    }

    @Test func aReloadThatNoLongerFindsATableDropsIt() {
        var cache = SchemaColumnCache()
        _ = cache.store([key("orders"): [column("id")]], asked: [key("orders")], startedAt: cache.epoch, now: start)
        let changed = cache.store([:], asked: [key("orders")], startedAt: cache.epoch, now: start)
        #expect(changed)
        #expect(cache.columns.isEmpty)
    }

    @Test func anUnchangedReloadIsNoChange() {
        var cache = SchemaColumnCache()
        _ = cache.store([key("orders"): [column("id")]], asked: [key("orders")], startedAt: cache.epoch, now: start)
        let later = start.addingTimeInterval(SchemaCachePolicy.maxAge + 1)
        #expect(cache.stale(now: later) == [key("orders")])
        let changed = cache.store([key("orders"): [column("id")]], asked: [key("orders")], startedAt: cache.epoch, now: later)
        #expect(!changed)
        #expect(cache.stale(now: later).isEmpty, "it counts as loaded again")
    }

    @Test func aFailedReloadKeepsTheListAndIsNotRetriedAtOnce() {
        var cache = SchemaColumnCache()
        _ = cache.store([key("orders"): [column("id")]], asked: [key("orders")], startedAt: cache.epoch, now: start)
        let later = start.addingTimeInterval(SchemaCachePolicy.maxAge + 1)
        cache.recordFailure([key("orders"), key("customers")], startedAt: cache.epoch, now: later)
        #expect(cache.columns[key("orders")] != nil)
        #expect(cache.stale(now: later).isEmpty)
        #expect(!cache.needsLoad(key("customers"), now: later))
        #expect(cache.stale(now: later.addingTimeInterval(SchemaCachePolicy.failureBackoff + 1)) == [key("orders")])
    }

    // A load started before DDL answers with the old columns: they must not come back.
    @Test func aLoadStartedBeforeADropIsNotStored() {
        var cache = SchemaColumnCache()
        let before = cache.epoch
        cache.invalidate([key("orders")])
        let changed = cache.store([key("orders"): [column("old")], key("customers"): [column("id")]], asked: [key("orders"), key("customers")],
                                  startedAt: before, now: start)
        #expect(changed)
        #expect(cache.columns[key("orders")] == nil)
        #expect(cache.columns[key("customers")] != nil, "other tables of the same load are kept")
        #expect(cache.needsLoad(key("orders"), now: start), "not a miss either: it loads again")
        _ = cache.store([key("orders"): [column("new")]], asked: [key("orders")], startedAt: cache.epoch, now: start)
        #expect(cache.columns[key("orders")]?.map(\.name) == ["new"])
    }

    @Test func aFailureFromBeforeADropDoesNotDelayTheNextLoad() {
        var cache = SchemaColumnCache()
        let before = cache.epoch
        cache.invalidate([key("orders")])
        cache.recordFailure([key("orders"), key("customers")], startedAt: before, now: start)
        #expect(cache.needsLoad(key("orders"), now: start))
        #expect(!cache.needsLoad(key("customers"), now: start))
    }

    @Test func clearingDropsEverythingIncludingLoadsInFlight() {
        var cache = SchemaColumnCache()
        _ = cache.store([key("orders"): [column("id")]], asked: [key("orders"), key("gone")], startedAt: cache.epoch, now: start)
        let before = cache.epoch
        cache.removeAll()
        #expect(cache.columns.isEmpty)
        #expect(cache.needsLoad(key("gone"), now: start))
        let changed = cache.store([key("orders"): [column("id")]], asked: [key("orders")], startedAt: before, now: start)
        #expect(!changed)
        #expect(cache.columns.isEmpty)
    }

    @Test func manyInvalidationsStayBounded() {
        var cache = SchemaColumnCache()
        for index in 0..<30_000 { cache.invalidate([key("t\(index)")]) }
        #expect(cache.trackedInvalidations <= SchemaColumnCache.maxTrackedInvalidations)
        let before = cache.epoch
        _ = cache.store([key("orders"): [column("id")]], asked: [key("orders")], startedAt: before, now: start)
        #expect(cache.columns[key("orders")] != nil)
    }

    @Test func droppedDatabasesAreForgotten() {
        var cache = SchemaColumnCache()
        let events = TableKey(catalog: "lake", database: "web", table: "events")
        let all: [TableKey: [ColumnInfo]] = [key("orders"): [column("id")], key("leads", in: "crm"): [column("id")], events: [column("id")]]
        _ = cache.store(all, asked: all.keys, startedAt: cache.epoch, now: start)
        let dropped = cache.keep(databases: [DatabasePath(database: "CRM")], in: "default_catalog")
        #expect(dropped)
        #expect(Set(cache.columns.keys) == [key("leads", in: "crm"), events], "another catalog's databases are its own")
        let droppedAgain = cache.keep(databases: [DatabasePath(database: "crm")], in: "default_catalog")
        #expect(!droppedAgain)
        let droppedCatalog = cache.keep(catalogs: ["default_catalog"])
        #expect(droppedCatalog)
        #expect(Set(cache.columns.keys) == [key("leads", in: "crm")])
    }

    // Asking a remote metastore again is left to Refresh.
    @Test func columnsOfExternalCatalogsDoNotAge() {
        var cache = SchemaColumnCache()
        let events = TableKey(catalog: "lake", database: "web", table: "events")
        _ = cache.store([key("orders"): [column("id")], events: [column("id")]], asked: [key("orders"), events], startedAt: cache.epoch, now: start)
        #expect(cache.stale(now: start.addingTimeInterval(SchemaCachePolicy.maxAge + 1)) == [key("orders")])
    }

    // `Orders` and `orders` are two tables of StarRocks, one completion key.
    @Test func tablesThatDifferOnlyByCaseOfferEveryColumnOnce() {
        let byKey = SchemaColumnCache.byKey(["Orders": [column("id"), column("Legacy", 2)], "orders": [column("ID"), column("total", 2)]],
                                            database: ServerDatabase(name: "Shop"), preferred: { $0 == "orders" ? "orders" : nil })
        #expect(byKey[key("orders")]?.map(\.name) == ["ID", "total", "Legacy"], "the listed table first, then what only the other has")
    }
}

@Suite("Completion column preload plan")
struct ColumnPreloadPlanTests {
    private func index(_ count: Int, database: String = "shop") -> SchemaIndex {
        SchemaIndex(database: database, objects: (0..<count).map { SchemaSnapshot.ObjectEntry(name: "t\($0)", kind: .table) })
    }

    @Test func namedTablesComeFirstThenTheWholeDatabase() {
        let plan = ColumnPreloadPlan(index: index(50), named: [key("t3"), key("T1"), key("nowhere"), key("t2", in: "crm")]) { _ in false }
        #expect(plan.steps == [.tables(["t1", "t3"]), .wholeDatabase])
    }

    // Reading the whole database for a table created a moment ago would cost a scan of all of it.
    @Test func aFewNewTablesLoadOneByOne() {
        let plan = ColumnPreloadPlan(index: index(500), named: [key("t498")]) { (table: TableKey) -> Bool in
            !["t497", "t498", "t499"].contains(table.table)
        }
        #expect(plan.steps == [.tables(["t498", "t497", "t499"])])
        #expect(ColumnPreloadPlan(index: index(500), named: []) { _ in true }.steps.isEmpty)
    }

    @Test func knownTablesAndWhatHasNoColumnsOfItsOwnAreLeftOut() {
        let objects: [SchemaSnapshot.ObjectEntry] = [.init(name: "orders", kind: .table), .init(name: "v_orders", kind: .view),
                                                     .init(name: "mv_daily", kind: .asyncMaterializedView),
                                                     .init(name: "mv_by_city", kind: .syncMaterializedView),
                                                     .init(name: "hive_orders", kind: .externalTable), .init(name: "v_system", kind: .systemView)]
        let plan = ColumnPreloadPlan(index: SchemaIndex(database: "shop", objects: objects), named: []) { $0 == key("orders") }
        #expect(plan.steps == [.tables(["v_orders", "mv_daily"])])
    }

    @Test func aHugeDatabaseLoadsOnlyWhatTheEditorNames() {
        let plan = ColumnPreloadPlan(index: index(20_000), named: [key("t19999"), key("t5")]) { _ in false }
        #expect(plan.steps == [.tables(["t5", "t19999"])])
        #expect(ColumnPreloadPlan(index: index(20_000), named: []) { _ in false }.steps.isEmpty)
        let limit = ColumnPreloadPlan.tableLimit
        #expect(ColumnPreloadPlan(index: index(limit), named: []) { _ in false }.steps == [.wholeDatabase])
    }

    @Test func manyNamedTablesLoadInSmallSteps() {
        let named = Set((0..<20).map { key("t\($0)") })
        let huge = ColumnPreloadPlan(index: index(5_000), named: named) { _ in false }
        #expect(huge.steps.count == 3)
        for step in huge.steps {
            guard case let .tables(names) = step else {
                Issue.record("a huge database is never read as a whole")
                continue
            }
            #expect(names.count <= ColumnPreloadPlan.batchSize)
        }
        let ordinary = ColumnPreloadPlan(index: index(100), named: named) { _ in false }
        #expect(ordinary.steps.count == 2 && ordinary.steps.last == .wholeDatabase)
    }

    @Test func oldColumnsReloadOneByOneOrWithTheWholeDatabase() {
        let few = Set((0..<3).map { key("t\($0)") })
        #expect(ColumnPreloadPlan(index: index(100), reloading: few).steps == [.tables(["t0", "t1", "t2"])])
        let many = Set((0..<50).map { key("t\($0)") })
        #expect(ColumnPreloadPlan(index: index(100), reloading: many).steps == [.wholeDatabase])
        #expect(ColumnPreloadPlan(index: index(20_000), reloading: many).steps.count == 7, "a huge database is never read as a whole")
        #expect(ColumnPreloadPlan(index: index(100), reloading: [key("gone")]).steps.isEmpty)
    }

    @Test func tablesThatDifferOnlyByCaseAreBothLoaded() {
        let objects: [SchemaSnapshot.ObjectEntry] = [.init(name: "Orders", kind: .table), .init(name: "orders", kind: .table)]
        let plan = ColumnPreloadPlan(index: SchemaIndex(database: "shop", objects: objects), named: [key("orders")]) { _ in false }
        #expect(plan.steps == [.tables(["Orders", "orders"])])
    }
}

@Suite("Names a SQL text uses")
struct SQLMentionedNamesTests {
    @Test func findsTablesQualifiedOrNot() {
        let found = SQLMentionedNames(sql: "SELECT o.id FROM orders o JOIN `crm`.`Leads` l ON l.id = o.lead_id", currentDatabase: "shop")
        #expect(found.tables.isSuperset(of: [key("orders"), key("leads", in: "crm")]))
        #expect(found.databases.contains(DatabasePath(database: "crm")))
    }

    @Test func threePartNamesAndTheSessionsCatalog() {
        let found = SQLMentionedNames(sql: "SELECT e.id, lake.web.events.id, shop.orders.id FROM lake.web.events e JOIN leads", currentCatalog: "hive",
                                      currentDatabase: "crm")
        #expect(found.tables.isSuperset(of: [TableKey(catalog: "lake", database: "web", table: "events"),
                                             TableKey(catalog: "hive", database: "crm", table: "leads"),
                                             TableKey(catalog: "hive", database: "shop", table: "orders")]))
        #expect(found.databases.isSuperset(of: [DatabasePath(catalog: "lake", database: "web"), DatabasePath(catalog: "hive", database: "crm")]))
    }

    // `FROM crm.` names a database before it names a table.
    @Test func aNameBeforeADotMayBeADatabase() {
        let (shop, crm) = (DatabasePath(database: "shop"), DatabasePath(database: "crm"))
        for sql in ["SELECT * FROM crm.", "SELECT * FROM `crm`. WHERE 1", "SELECT crm.", "SELECT * FROM crm.leads"] {
            #expect(SQLMentionedNames(sql: sql, currentDatabase: "shop").databases == [shop, crm], "\(sql)")
        }
        #expect(SQLMentionedNames(sql: "SELECT * FROM crm", currentDatabase: "shop").databases == [shop])
        #expect(SQLMentionedNames(sql: "SELECT * FROM lake.web.", currentDatabase: nil).databases.contains(DatabasePath(catalog: "lake", database: "web")))
    }

    @Test func longTextIsCutNotSkipped() {
        let text = "SELECT * FROM orders;\n" + String(repeating: "SELECT 1;\n", count: 100_000) + "SELECT * FROM customers"
        let found = SQLMentionedNames(sql: text, currentDatabase: "shop", maxLength: 1_000)
        #expect(found.tables.contains(key("orders")))
        #expect(!found.tables.contains(key("customers")))
    }

    @Test func anyTextIsSafe() {
        for text in ["", ".", "`", "a.", "a.b.c.d.", "'", "/*! x", "😀.😀", String(repeating: "a.", count: 5_000)] {
            _ = SQLMentionedNames(sql: text, currentDatabase: "shop", maxLength: 3)
            _ = SQLMentionedNames(sql: text, currentDatabase: nil)
        }
    }
}
