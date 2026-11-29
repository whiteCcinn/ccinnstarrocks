import CcinnStarRocksKit
import Foundation
import StarRocksKit
import Testing
@testable import CcinnStarRocks

private func key(_ table: String, in database: String = "shop") -> TableKey { TableKey(database: database, table: table) }

private let refusal = StarRocksError(.server, "SELECT command denied", code: 1142)
private let broken = StarRocksError(.network, "The connection broke")

private typealias ColumnQuery = CompletionSchemaServer.ColumnQuery

@Suite("Completion schema: snapshots and requests", .serialized)
@MainActor
struct CompletionSchemaRequestTests {
    private let server = CompletionSchemaServer(tables: ["shop": ["orders": [column("id"), column("total", 2)], "customers": [column("id")]],
                                                         "crm": ["leads": [column("id")]]])

    private func harness() -> CompletionSchemaHarness {
        let harness = CompletionSchemaHarness(server)
        harness.setDatabases(["shop", "crm", "information_schema"])
        harness.list(["orders", "customers"], in: "shop")
        harness.list(["leads"], in: "crm")
        return harness
    }

    @Test func oneIndexPerLoadIsSharedByEverySnapshot() {
        let harness = harness()
        harness.publish("shop")
        let first = harness.snapshot("shop")
        let second = harness.snapshot("crm")
        #expect(first.indexes[DatabasePath(database: "shop")] === second.indexes[DatabasePath(database: "shop")])
        #expect(first.currentDatabase == "shop" && second.currentDatabase == "crm")
        #expect(first.objects(in: "SHOP")?.map(\.name) == ["orders", "customers"])
        #expect(first.objects(in: "crm") == nil, "not loaded")
        let version = harness.store.version
        harness.publish("shop")
        #expect(harness.store.version == version + 1)
        #expect(harness.snapshot("shop").indexes[DatabasePath(database: "shop")] !== first.indexes[DatabasePath(database: "shop")], "a reload builds a new one")
        #expect(first.objects(in: "shop")?.count == 2, "a snapshot never changes")
    }

    @Test func commentsReachTheSnapshot() {
        let harness = harness()
        var orders = DatabaseObject(catalog: "default_catalog", database: "shop", name: "orders", kind: .table)
        orders.comment = "One row per order"
        harness.objectLists["shop"] = [orders]
        harness.publish("shop")
        #expect(harness.snapshot("shop").object(named: "ORDERS", in: "shop")?.comment == "One row per order")
    }

    @Test func missingColumnsLoadAndChangeTheVersionOnce() async {
        let harness = harness()
        harness.publish("shop")
        let version = harness.store.version
        await harness.store.load(columns: [key("orders"), key("customers")], databases: []).value
        #expect(harness.columns("shop", "orders") == ["id", "total"])
        #expect(harness.columns("shop", "customers") == ["id"])
        #expect(harness.store.version == version + 1)
        #expect(await server.columnQueries == [ColumnQuery(database: "shop", tables: ["customers", "orders"])], "one query for both")
    }

    @Test func theSameTableIsNotAskedForTwiceAtOnce() async {
        let harness = harness()
        harness.publish("shop")
        await server.hold()
        let first = harness.store.load(columns: [key("orders")], databases: [])
        let second = harness.store.load(columns: [key("orders"), key("customers")], databases: [])
        #expect(await harness.eventually { await server.heldQueries.count == 2 })
        #expect(await server.columnQueries.map(\.tables) == [["orders"], ["customers"]])
        await server.release()
        await first.value
        await second.value
        #expect(harness.columns("shop", "orders") != nil && harness.columns("shop", "customers") != nil)
    }

    // The editor cancels the request of the previous key; what it asked for still arrives.
    @Test func aCancelledRequestStillFillsTheCache() async {
        let harness = harness()
        harness.publish("shop")
        let loading = harness.store.load(columns: [key("orders")], databases: [])
        loading.cancel()
        #expect(await harness.eventually { harness.columns("shop", "orders") != nil })
    }

    @Test func aMissingTableIsAskedForOnceAMinute() async {
        let harness = harness()
        harness.publish("shop")
        for _ in 0..<5 { await harness.store.load(columns: [key("ord")], databases: []).value }
        #expect(await server.columnQueries.count == 1)
        harness.now += SchemaCachePolicy.failureBackoff + 1
        await harness.store.load(columns: [key("ord")], databases: []).value
        #expect(await server.columnQueries.count == 2)
    }

    // The old cache asked again on every key when the server refused.
    @Test func aRefusingServerIsAskedOnceAMinute() async {
        let harness = harness()
        harness.publish("shop")
        await server.refuseColumns(refusal)
        for _ in 0..<5 { await harness.store.load(columns: [key("orders")], databases: []).value }
        #expect(await server.columnQueries.count == 1)
        await server.refuseColumns(nil)
        harness.now += SchemaCachePolicy.failureBackoff + 1
        await harness.store.load(columns: [key("orders")], databases: []).value
        #expect(harness.columns("shop", "orders") != nil)
    }

    @Test func missingListsLoadOnceAndFailuresWait() async {
        let harness = harness()
        await harness.store.load(columns: [], databases: [DatabasePath(database: "SHOP"), DatabasePath(database: "nowhere")]).value
        #expect(harness.listLoads == ["shop"], "an unknown database is not asked for")
        harness.objectLists["crm"] = nil
        for _ in 0..<3 { await harness.store.load(columns: [], databases: [DatabasePath(database: "crm")]).value }
        #expect(harness.listLoads == ["shop", "crm"])
    }

    // Keys are lower-cased, and StarRocks compares names exactly: 1.5 never found the columns of `Invoices`.
    @Test func theServerIsAskedWithItsOwnSpelling() async {
        await server.set("Invoices", [column("id"), column("due", 2)], in: "shop")
        let harness = harness()
        harness.list(["Invoices"], in: "shop")
        await harness.store.load(columns: [key("invoices")], databases: []).value
        #expect(harness.listLoads == ["shop"], "only the list knows the spelling")
        #expect(await server.columnQueries == [ColumnQuery(database: "shop", tables: ["Invoices"])])
        #expect(harness.columns("shop", "INVOICES") == ["id", "due"])
    }

    @Test func tablesAndDatabasesThatDifferOnlyByCase() async {
        await server.set("Orders", [column("id"), column("legacy", 2)], in: "shop")
        await server.set("orders", [column("id"), column("only_here", 2)], in: "Shop")
        let harness = harness()
        harness.setDatabases(["Shop", "shop"])
        harness.list(["orders", "Orders"], in: "shop")
        harness.list(["orders", "big"], in: "Shop")
        harness.publish("shop")
        harness.publish("Shop")
        await harness.store.load(columns: [key("orders")], databases: []).value
        #expect(Set(await server.columnQueries.map(\.database)) == ["shop", "Shop"])
        #expect(await server.columnQueries.first { $0.database == "shop" }?.tables == ["Orders", "orders"])
        #expect(harness.snapshot("Shop").objects(in: "shop")?.map(\.name) == ["orders", "big"], "the tab's own database wins")
        #expect(harness.snapshot("shop").objects(in: "shop")?.map(\.name) == ["orders", "Orders"])
    }

    @Test func droppedDatabasesLeaveTheSnapshot() async {
        let harness = harness()
        harness.publish("shop")
        harness.publish("crm")
        await harness.store.load(columns: [key("leads", in: "crm")], databases: []).value
        harness.setDatabases(["shop"])
        let snapshot = harness.snapshot("shop")
        #expect(snapshot.objects(in: "crm") == nil)
        #expect(snapshot.columns(database: "crm", table: "leads") == nil)
        #expect(snapshot.objects(in: "shop") != nil)
    }

    @Test func twoWindowsOnOneConnectionAreIndependent() async {
        let first = harness()
        let second = harness()
        first.publish("shop")
        second.publish("shop")
        await first.store.load(columns: [key("orders")], databases: []).value
        first.store.stop()
        await second.store.load(columns: [key("orders")], databases: []).value
        #expect(second.columns("shop", "orders") != nil)
    }

    // The window closes while requests wait, on a query of their own and on a list still loading: they end, whether the
    // server gives up its query or answers it, and closing twice is closing once.
    @Test(arguments: [false, true])
    func requestsThatWaitEndWhenTheWindowCloses(theServerAnswersAnyway: Bool) async {
        let harness = harness()
        if theServerAnswersAnyway { await server.answerCancelledQueries() }
        harness.publish("shop")
        await server.hold()
        let running = harness.store.load(columns: [key("orders")], databases: [])
        let joined = harness.store.load(columns: [key("orders"), key("customers")], databases: [])
        let behindAList = harness.store.load(columns: [key("leads", in: "crm")], databases: [DatabasePath(database: "crm")])
        #expect(await harness.eventually { await server.heldQueries.count >= 2 })
        harness.store.stop()
        harness.store.stop()
        await server.release()
        for task in [running, joined, behindAList] { await task.value }
        await harness.store.load(columns: [key("orders")], databases: [DatabasePath(database: "crm")]).value
        #expect(harness.columns("shop", "orders") == nil)
        #expect(await server.expiredGates == 0)
    }

    // The load's task exists but has not begun when the window closes.
    @Test func aLoadThatHasNotBegunAsksNothingOfAClosedConnection() async {
        let harness = harness()
        harness.publish("shop")
        harness.store.setCatalogs(["default_catalog", "lake"])
        let load = harness.store.load(columns: [key("orders")], databases: [DatabasePath(database: "crm")], catalogs: ["lake"])
        harness.store.stop()
        await load.value
        #expect(await server.columnQueries.isEmpty)
        #expect(harness.listLoads.isEmpty && harness.catalogLoads.isEmpty)
    }

    @Test func aLoadThatHasNotBegunIsNotLeftWaiting() async {
        let harness = harness()
        harness.publish("shop")
        await server.hold()
        let load = harness.store.load(columns: [key("orders")], databases: [])
        harness.store.stop()
        await server.release()
        await load.value
        #expect(await server.expiredGates == 0)
        #expect(await server.columnQueries.isEmpty)
    }

    // Closing the window, then connecting again: the old window's late answers go nowhere.
    @Test(arguments: [false, true])
    func nothingArrivesAfterStop(theServerAnswersAnyway: Bool) async {
        let harness = harness()
        harness.publish("shop")
        if theServerAnswersAnyway { await server.answerCancelledQueries() }
        await server.hold()
        let loading = harness.store.load(columns: [key("orders")], databases: [])
        #expect(await harness.eventually { await !server.heldQueries.isEmpty })
        let version = harness.store.version
        harness.store.stop()
        await server.release()
        await loading.value
        harness.publish("shop")
        harness.focus("shop")
        harness.setDatabases([])
        await harness.settle()
        #expect(harness.store.version == version)
        #expect(harness.columns("shop", "orders") == nil)
        #expect(await server.columnQueries.count == 1)
    }
}

@Suite("Completion schema: DDL and age", .serialized)
@MainActor
struct CompletionSchemaChangeTests {
    private let server = CompletionSchemaServer(tables: ["shop": ["orders": [column("id")], "customers": [column("id")]]])

    private func harness() -> CompletionSchemaHarness {
        let harness = CompletionSchemaHarness(server)
        harness.setDatabases(["shop", "crm"])
        harness.list(["orders", "customers"], in: "shop")
        harness.publish("shop")
        return harness
    }

    private func change(_ sql: String) -> SchemaChange { SchemaChange(sql: sql, currentDatabase: "shop") }

    @Test func alterDropsTheColumnsAndOnlyThose() async {
        let harness = harness()
        await harness.store.load(columns: [key("orders"), key("customers")], databases: []).value
        await server.set("orders", [column("id"), column("paid_at", 2)], in: "shop")
        harness.store.schemaDidChange(change("ALTER TABLE orders ADD COLUMN paid_at DATETIME"))
        #expect(harness.columns("shop", "orders") == nil)
        #expect(harness.columns("shop", "customers") == ["id"])
        await harness.store.load(columns: [key("orders")], databases: []).value
        #expect(harness.columns("shop", "orders") == ["id", "paid_at"])
    }

    @Test func columnsReadBeforeTheAlterAreNotBelieved() async {
        let harness = harness()
        await server.hold()
        let before = harness.store.load(columns: [key("orders")], databases: [])
        #expect(await harness.eventually { await !server.heldQueries.isEmpty })
        await server.set("orders", [column("id"), column("paid_at", 2)], in: "shop")
        harness.store.schemaDidChange(change("ALTER TABLE orders ADD COLUMN paid_at DATETIME"))
        await server.stopHolding()
        // A request right after the DDL does not wait for the old answer.
        await harness.store.load(columns: [key("orders")], databases: []).value
        #expect(harness.columns("shop", "orders") == ["id", "paid_at"])
        #expect(await server.heldQueries.count == 1, "the older query is still out")
        await server.release()
        await before.value
        #expect(harness.columns("shop", "orders") == ["id", "paid_at"], "the older answer arrived last and is ignored")
    }

    @Test func aCreatedTableIsSuggestedRightAfterTheReload() async {
        let harness = harness()
        await harness.store.load(columns: [key("refunds")], databases: []).value // asked for before it existed
        await server.set("refunds", [column("id")], in: "shop")
        harness.store.schemaDidChange(change("CREATE TABLE refunds (id INT)"))
        harness.list(["orders", "customers", "refunds"], in: "shop")
        harness.publish("shop")
        #expect(harness.snapshot("shop").object(named: "refunds", in: "shop") != nil)
        await harness.store.load(columns: [key("refunds")], databases: []).value
        #expect(harness.columns("shop", "refunds") == ["id"], "having been missing does not delay it")
    }

    // Dropped by another client, or with its database (DROP DATABASE, then CREATE DATABASE): only the new list says so.
    @Test func columnsOfTablesNoLongerListedAreForgotten() async {
        let harness = harness()
        await harness.store.load(columns: [key("orders"), key("customers")], databases: []).value
        harness.list(["orders"], in: "shop")
        let version = harness.store.version
        harness.publish("shop")
        #expect(harness.columns("shop", "customers") == nil)
        #expect(harness.columns("shop", "orders") == ["id"])
        #expect(harness.store.version == version + 1)
        harness.setDatabases(["shop", "Shop"])
        harness.publish("shop")
        harness.objectLists["Shop"] = []
        harness.publish("Shop")
        #expect(harness.columns("shop", "orders") == ["id"], "another database of that name in other letter case may have it")
    }

    // The caller reloads the object list after DDL; the constraints come with it, without a query of their own.
    @Test func declaredConstraintsFollowTheObjectList() async {
        let harness = harness()
        var orders = DatabaseObject(catalog: "default_catalog", database: "shop", name: "orders", kind: .table)
        orders.properties["foreign_key_constraints"] = "(customer_id) REFERENCES default_catalog.shop.customers(id)"
        harness.objectLists["shop"] = [orders] + CompletionSchemaHarness.tables(["customers"], in: ServerDatabase(name: "shop"))
        harness.publish("shop")
        #expect(await harness.eventually { harness.snapshot("shop").relationshipsByTable[key("customers")]?.count == 1 })
        harness.list(["orders", "customers"], in: "shop")
        harness.publish("shop")
        #expect(await harness.eventually { harness.snapshot("shop").relationshipsByTable.isEmpty })
    }

    @Test func listsOfOtherDatabasesInUseReloadToo() async {
        for text in ["SELECT * FROM crm.", "SELECT * FROM crm.leads l WHERE l.", "SELECT * FROM `CRM`.le"] {
            let harness = harness()
            harness.list(["leads"], in: "crm")
            harness.publish("crm")
            harness.store.requested(in: "shop", text: text)
            await harness.settle()
            #expect(harness.listLoads.isEmpty, "nothing is old yet")
            harness.list(["leads", "added_elsewhere"], in: "crm")
            harness.now += SchemaCachePolicy.maxAge + 100
            harness.store.requested(in: "shop", text: text)
            #expect(await harness.eventually { harness.snapshot("shop").object(named: "added_elsewhere", in: "crm") != nil }, "\(text)")
        }
    }

    @Test func listsOfDatabasesNotInUseDoNotReload() async {
        let harness = harness()
        harness.list(["leads"], in: "crm")
        harness.publish("crm")
        harness.now += SchemaCachePolicy.maxAge + 100
        harness.store.requested(in: "shop", text: "SELECT crm FROM orders")
        #expect(await harness.eventually { harness.listLoads == ["shop"] })
        await harness.settle()
        #expect(harness.listLoads == ["shop"])
    }

    @Test func aDroppedDatabaseIsForgottenAtOnce() async {
        await server.set("leads", [column("id")], in: "crm")
        let harness = harness()
        harness.list(["leads"], in: "crm")
        harness.publish("crm")
        await harness.store.load(columns: [key("leads", in: "crm"), key("orders")], databases: []).value
        harness.store.schemaDidChange(change("DROP DATABASE crm"))
        let snapshot = harness.snapshot("shop")
        #expect(snapshot.objects(in: "crm") == nil)
        #expect(snapshot.columns(database: "crm", table: "leads") == nil)
        #expect(snapshot.columns(database: "shop", table: "orders") != nil)
        // Created again by the next statement: its list is what the server says now.
        harness.store.schemaDidChange(change("CREATE DATABASE crm"))
        harness.list([], in: "crm")
        harness.publish("crm")
        #expect(harness.snapshot("shop").objects(in: "crm")?.isEmpty == true)
    }

    @Test func aListOfADatabaseNoLongerListedIsNotKept() async {
        let harness = harness()
        harness.setDatabases(["shop"])
        harness.list([], in: "crm")
        harness.publish("crm") // it was on its way
        #expect(harness.snapshot("shop").objects(in: "crm") == nil)
        harness.setDatabases(["shop", "crm"])
        harness.list(["leads"], in: "crm")
        await harness.store.load(columns: [], databases: [DatabasePath(database: "crm")]).value
        #expect(harness.snapshot("shop").objects(in: "crm")?.map(\.name) == ["leads"])
    }

    @Test func listsThatArriveBeforeTheDatabasesAreKnownAreKept() async {
        let harness = CompletionSchemaHarness(server)
        harness.list(["orders"], in: "shop")
        harness.publish("shop")
        #expect(harness.snapshot("shop").objects(in: "shop") != nil)
        harness.setDatabases(["shop"])
        #expect(harness.snapshot("shop").objects(in: "shop") != nil)
    }

    @Test func refreshLoadsEverythingAgain() async {
        let harness = harness()
        await harness.store.load(columns: [key("orders"), key("gone")], databases: []).value
        harness.store.reset()
        #expect(harness.columns("shop", "orders") == nil)
        await harness.store.load(columns: [key("orders"), key("gone")], databases: []).value
        #expect(harness.columns("shop", "orders") != nil)
        #expect(await server.columnQueries.count == 2, "what was missing is asked for again too")
    }

    @Test func oldListsAndColumnsReloadInTheBackground() async {
        let harness = harness()
        harness.focus("shop")
        #expect(await harness.eventually { harness.columns("shop", "orders") != nil })
        await harness.settle()
        await server.set("orders", [column("id"), column("paid_at", 2)], in: "shop")
        harness.requested("shop")
        await harness.settle()
        #expect(harness.listLoads.isEmpty, "nothing is old yet")
        harness.now += SchemaCachePolicy.maxAge + 60
        harness.requested("shop")
        #expect(await harness.eventually { harness.columns("shop", "orders") == ["id", "paid_at"] })
        #expect(harness.listLoads == ["shop"])
        let queries = await server.columnQueries.count
        for _ in 0..<5 { harness.requested("shop") }
        await harness.settle()
        #expect(await server.columnQueries.count == queries, "every key does not check again")
    }
}

/// Columns that got old reload whatever database the tab is in.
@Suite("Completion schema: old columns", .serialized)
@MainActor
struct CompletionOldColumnsTests {
    private let server = CompletionSchemaServer(tables: ["shop": ["orders": [column("id")]], "crm": ["leads": [column("id")]]])

    private func harness() async -> CompletionSchemaHarness {
        let harness = CompletionSchemaHarness(server)
        harness.setDatabases(["shop", "crm", "information_schema"])
        harness.list(["orders"], in: "shop")
        harness.publish("shop")
        await harness.store.load(columns: [key("orders")], databases: []).value
        await server.set("orders", [column("id"), column("paid_at", 2)], in: "shop")
        return harness
    }

    private func reloads(_ harness: CompletionSchemaHarness, in database: String?) async -> Bool {
        harness.store.requested(in: database)
        await harness.settle()
        let early = harness.columns("shop", "orders")
        #expect(early == ["id"], "not before it is old")
        harness.now += SchemaCachePolicy.maxAge + 100
        harness.store.requested(in: database)
        return await harness.eventually { harness.columns("shop", "orders") == ["id", "paid_at"] }
    }

    @Test func inATabWithoutADatabase() async {
        let harness = await harness()
        harness.focus(nil)
        #expect(await reloads(harness, in: nil))
    }

    @Test func inATabInASystemDatabase() async {
        let harness = await harness()
        harness.focus("information_schema")
        #expect(await reloads(harness, in: "information_schema"))
    }

    @Test func inATabInAnotherCatalog() async {
        let harness = await harness()
        harness.store.focus(on: ServerDatabase(catalog: "lake", name: "web"), text: "")
        #expect(await reloads(harness, in: nil))
    }

    @Test func inATabWhoseOwnListCannotBeLoaded() async {
        let harness = await harness()
        harness.focus("crm") // no list: it fails
        #expect(await harness.eventually { harness.listLoads.contains("crm") })
        #expect(await reloads(harness, in: "crm"))
    }

    @Test func whileTheFocusedDatabasesLoadIsBackingOff() async {
        let harness = await harness()
        harness.list(["leads"], in: "crm")
        harness.publish("crm")
        await server.refuseColumns(broken)
        harness.focus("crm")
        await harness.settle()
        await server.refuseColumns(nil)
        harness.now += SchemaCachePolicy.maxAge + 100
        // A minute has passed too: both go on.
        harness.requested("crm")
        #expect(await harness.eventually { harness.columns("shop", "orders") == ["id", "paid_at"] })
        #expect(await harness.eventually { harness.columns("crm", "leads") != nil })
    }

    @Test func aFailingReloadIsNotRepeatedOnEveryKey() async {
        let harness = await harness()
        harness.focus(nil)
        await server.refuseColumns(refusal)
        let before = await server.columnQueries.count
        harness.now += SchemaCachePolicy.maxAge + 100
        for _ in 0..<10 { harness.store.requested(in: nil) }
        await harness.settle()
        harness.now += 31 // the next look at what is old
        for _ in 0..<10 { harness.store.requested(in: nil) }
        await harness.settle()
        #expect(await server.columnQueries.count == before + 1, "once, and then not for a minute")
        #expect(harness.columns("shop", "orders") == ["id"], "what is known stays")
        await server.refuseColumns(nil)
        harness.now += SchemaCachePolicy.failureBackoff + 31
        harness.store.requested(in: nil)
        #expect(await harness.eventually { harness.columns("shop", "orders") == ["id", "paid_at"] })
    }

    @Test func oldColumnsThatAreRefusedDoNotKeepOthersOld() async {
        await server.set("leads", [column("id")], in: "crm")
        let harness = await harness()
        harness.list(["leads"], in: "crm")
        harness.publish("crm")
        await harness.store.load(columns: [key("leads", in: "crm")], databases: []).value
        await server.set("leads", [column("id"), column("new", 2)], in: "crm")
        harness.focus(nil)
        // `crm` sorts before `shop`.
        await server.refuseColumns { $0.database == "crm" }
        harness.now += SchemaCachePolicy.maxAge + 100
        harness.store.requested(in: nil)
        #expect(await harness.eventually { harness.columns("shop", "orders") == ["id", "paid_at"] })
        await harness.settle()
        let asked = await server.columnQueries.filter { $0.database == "crm" }.count
        harness.now += 31
        harness.store.requested(in: nil)
        await harness.settle()
        #expect(await server.columnQueries.filter { $0.database == "crm" }.count == asked, "not again within a minute")
        #expect(harness.columns("crm", "leads") == ["id"])
    }

    @Test func nothingReloadsAfterTheWindowClosed() async {
        let harness = await harness()
        harness.store.stop()
        let before = await server.columnQueries.count
        harness.now += SchemaCachePolicy.maxAge + 100
        harness.store.requested(in: nil)
        await harness.settle()
        #expect(await server.columnQueries.count == before)
    }
}

@Suite("Completion schema: background columns", .serialized)
@MainActor
struct CompletionPreloadTests {
    private func harness(_ server: CompletionSchemaServer) -> CompletionSchemaHarness {
        let harness = CompletionSchemaHarness(server)
        harness.setDatabases(["shop", "crm", "information_schema"])
        return harness
    }

    /// A harness whose `shop` has `count` tables, listed but not published yet.
    private func shop(_ count: Int) -> (CompletionSchemaServer, CompletionSchemaHarness) {
        let server = CompletionSchemaServer(tables: ["shop": CompletionSchemaServer.numbered(count), "crm": ["leads": [column("id")]]])
        let harness = harness(server)
        harness.list((0..<count).map { "t\($0)" }, in: "shop")
        harness.list(["leads"], in: "crm")
        return (server, harness)
    }

    private static let whole = ColumnQuery(database: "shop", tables: nil)

    @Test func startsOnceTheListHasLoadedNamedTablesFirst() async {
        let (server, harness) = shop(50)
        harness.focus("shop", text: "SELECT * FROM t3 JOIN shop.T1 ON 1 = 1")
        #expect(await harness.eventually { harness.columns("shop", "t49") != nil })
        #expect(harness.listLoads == ["shop"], "the list is loaded too when it is not")
        #expect(await server.columnQueries == [ColumnQuery(database: "shop", tables: ["t1", "t3"]), Self.whole])
        #expect(await server.mostColumnQueriesInFlight == 1)
    }

    @Test func noTabNoLoadAndNeverASystemDatabase() async {
        let (server, harness) = shop(3)
        harness.list(["tables"], in: "information_schema")
        harness.publish("shop")
        harness.publish("information_schema")
        harness.focus(nil)
        await harness.settle()
        harness.focus("information_schema", text: "SELECT * FROM tables")
        await harness.settle()
        harness.focus("nowhere")
        await harness.settle()
        #expect(await server.columnQueries.isEmpty)
    }

    // A longer list of names would cost a scan of the whole database for every batch.
    @Test func anOrdinaryDatabaseIsOneQueryThatChangesTheVersionOnce() async {
        let (server, harness) = shop(450)
        harness.publish("shop")
        let version = harness.store.version
        harness.focus("shop")
        #expect(await harness.eventually { harness.columns("shop", "t449") != nil })
        await harness.settle()
        #expect(await server.columnQueries == [Self.whole])
        #expect(harness.store.version == version + 1)
    }

    @Test func aHugeDatabaseLoadsOnlyWhatTheEditorNamesAndTheRestOnDemand() async {
        let (server, harness) = shop(20_000)
        harness.focus("shop", text: "SELECT * FROM t19999")
        #expect(await harness.eventually { harness.columns("shop", "t19999") != nil })
        await harness.settle()
        #expect(await server.columnQueries == [ColumnQuery(database: "shop", tables: ["t19999"])])
        await harness.store.load(columns: [key("t15000")], databases: []).value
        #expect(harness.columns("shop", "t15000") != nil)
    }

    @Test func aNewTableLoadsByItself() async {
        let (server, harness) = shop(100)
        harness.publish("shop")
        harness.focus("shop")
        #expect(await harness.eventually { harness.columns("shop", "t99") != nil })
        await harness.settle()
        await server.set("refunds", [column("id")], in: "shop")
        harness.list((0..<100).map { "t\($0)" } + ["refunds"], in: "shop")
        harness.publish("shop")
        #expect(await harness.eventually { harness.columns("shop", "refunds") != nil })
        #expect(await server.columnQueries == [Self.whole, ColumnQuery(database: "shop", tables: ["refunds"])])
    }

    @Test func aRequestIsNotQueuedBehindTheBackgroundLoad() async {
        let (server, harness) = shop(600)
        harness.publish("shop")
        await server.hold { $0.tables == nil }
        harness.focus("shop")
        #expect(await harness.eventually { await server.heldQueries.count == 1 })
        await harness.store.load(columns: [key("t599")], databases: []).value
        await harness.store.load(columns: [key("t0")], databases: []).value
        #expect(harness.columns("shop", "t599") != nil && harness.columns("shop", "t0") != nil)
        #expect(await server.heldQueries.count == 1)
        await server.stopHolding()
        await server.release()
        #expect(await harness.eventually { harness.columns("shop", "t598") != nil })
    }

    @Test func theNextStepWaitsForARequestsQuery() async {
        let (server, harness) = shop(400)
        harness.publish("shop")
        await server.hold()
        harness.focus("shop", text: "SELECT * FROM t7")
        #expect(await harness.eventually { await server.heldQueries.count == 1 })
        let request = harness.store.load(columns: [key("leads", in: "crm")], databases: [])
        #expect(await harness.eventually { await server.heldQueries.count == 2 })
        await server.releaseFirst()
        await harness.settle()
        #expect(await server.heldQueries.map(\.database) == ["crm"], "the whole database is not read yet")
        await server.stopHolding()
        await server.release()
        await request.value
        #expect(await harness.eventually { harness.columns("shop", "t399") != nil })
    }

    @Test func anErrorStopsItUntilAMinuteLater() async {
        let (server, harness) = shop(1_000)
        harness.publish("shop")
        await server.refuseColumns(broken)
        harness.focus("shop")
        #expect(await harness.eventually { await server.columnQueries.count == 1 })
        for _ in 0..<5 {
            harness.requested("shop")
            harness.focus("shop")
            harness.publish("shop")
        }
        await harness.settle()
        #expect(await server.columnQueries.count == 1)
        await server.refuseColumns(nil)
        harness.now += SchemaCachePolicy.failureBackoff + 1
        harness.requested("shop")
        #expect(await harness.eventually { harness.columns("shop", "t999") != nil })
    }

    @Test func switchingTheDatabaseEndsTheOldLoadAfterItsQuery() async {
        let (server, harness) = shop(1_000)
        harness.publish("shop")
        harness.publish("crm")
        await server.hold { $0.database == "shop" }
        harness.focus("shop", text: "SELECT * FROM t5")
        #expect(await harness.eventually { await server.heldQueries.count == 1 })
        harness.focus("crm")
        await harness.settle()
        #expect(await server.columnQueries.count == 1, "one query at a time")
        await server.stopHolding()
        await server.release()
        #expect(await harness.eventually { harness.columns("crm", "leads") != nil })
        await harness.settle()
        #expect(await server.columnQueries.map(\.database) == ["shop", "crm"], "the old database's other step never runs")
        #expect(harness.columns("shop", "t5") != nil, "what its last query read is kept")
        // Back again: it goes on where it stopped.
        harness.focus("shop")
        #expect(await harness.eventually { harness.columns("shop", "t999") != nil })
        #expect(await server.mostColumnQueriesInFlight == 1)
    }

    @Test func switchingToADatabaseWhoseListIsNotLoadedYet() async {
        let (server, harness) = shop(400)
        harness.publish("shop")
        await server.hold { $0.database == "shop" }
        harness.focus("shop", text: "SELECT * FROM t5")
        #expect(await harness.eventually { await server.heldQueries.count == 1 })
        harness.focus("crm")
        await server.stopHolding()
        await server.release()
        #expect(await harness.eventually { harness.columns("crm", "leads") != nil })
        harness.focus("shop")
        #expect(await harness.eventually { harness.columns("shop", "t399") != nil }, "an ended load does not block the next one")
    }

    @Test func closingTheLastTabEndsIt() async {
        let (server, harness) = shop(1_000)
        harness.publish("shop")
        await server.hold()
        harness.focus("shop", text: "SELECT * FROM t5")
        #expect(await harness.eventually { await server.heldQueries.count == 1 })
        harness.focus(nil)
        await server.stopHolding()
        await server.release()
        await harness.settle()
        #expect(await server.columnQueries.count == 1)
    }

    @Test(arguments: [false, true])
    func stoppingCancelsTheRunningQuery(theServerAnswersAnyway: Bool) async {
        let (server, harness) = shop(1_000)
        if theServerAnswersAnyway { await server.answerCancelledQueries() }
        harness.publish("shop")
        await server.hold()
        harness.focus("shop")
        #expect(await harness.eventually { await server.heldQueries.count == 1 })
        harness.store.stop()
        await server.release()
        await harness.settle()
        #expect(await server.columnQueries.count == 1)
        #expect(harness.columns("shop", "t0") == nil)
    }

    @Test func aTableDroppedBetweenListAndColumnsIsLeftAlone() async {
        let server = CompletionSchemaServer(tables: ["shop": CompletionSchemaServer.numbered(3)])
        let harness = harness(server)
        harness.list(["t0", "gone", "t2"], in: "shop")
        harness.publish("shop")
        harness.focus("shop")
        #expect(await harness.eventually { harness.columns("shop", "t2") != nil })
        await harness.settle()
        harness.publish("shop")
        await harness.settle()
        #expect(await server.columnQueries.count == 1, "it is not asked for again at once")
        #expect(harness.columns("shop", "gone") == nil)
    }

    @Test func ddlDuringTheLoadReadsItsTableAgain() async {
        let server = CompletionSchemaServer(tables: ["shop": ["orders": [column("id")], "customers": [column("id")]]])
        let harness = harness(server)
        harness.list(["orders", "customers"], in: "shop")
        harness.publish("shop")
        await server.hold()
        harness.focus("shop")
        #expect(await harness.eventually { await server.heldQueries.count == 1 })
        await server.set("orders", [column("id"), column("paid_at", 2)], in: "shop")
        harness.store.schemaDidChange(SchemaChange(sql: "ALTER TABLE orders ADD COLUMN paid_at DATETIME", currentDatabase: "shop"))
        harness.publish("shop")
        await server.stopHolding()
        await server.release()
        #expect(await harness.eventually { harness.columns("shop", "orders") == ["id", "paid_at"] })
        #expect(harness.columns("shop", "customers") == ["id"])
    }

    // Five minutes later a database of fifty known tables is one query, not fifty.
    @Test func manyOldColumnsReloadWithTheWholeDatabase() async {
        let (server, harness) = shop(50)
        harness.publish("shop")
        harness.focus("shop")
        #expect(await harness.eventually { harness.columns("shop", "t49") != nil })
        await harness.settle()
        await server.set("t7", [column("id"), column("paid_at", 2)], in: "shop")
        harness.now += SchemaCachePolicy.maxAge + 60
        harness.requested("shop")
        #expect(await harness.eventually { harness.columns("shop", "t7") == ["id", "paid_at"] })
        await harness.settle()
        #expect(await server.columnQueries == [Self.whole, Self.whole])
    }

    private static func naming(_ count: Int) -> String { "SELECT * FROM " + (0..<count).map { "t\($0)" }.joined(separator: ", ") }

    // One table the server cannot describe must not keep those after it from loading, minute after minute.
    @Test func aStepRefusedForGoodIsSkipped() async {
        let server = CompletionSchemaServer(tables: ["shop": CompletionSchemaServer.numbered(3_000)])
        let harness = harness(server)
        harness.list((0..<3_000).map { "t\($0)" }, in: "shop")
        harness.publish("shop")
        await server.refuseColumns { ($0.tables ?? []).contains("t5") && ($0.tables?.count ?? 0) > 1 }
        harness.focus("shop", text: Self.naming(20))
        for _ in 0..<3 {
            await harness.settle()
            harness.now += SchemaCachePolicy.failureBackoff + 31
            harness.requested("shop")
        }
        #expect(await harness.eventually { harness.columns("shop", "t19") != nil })
        await harness.settle()
        #expect(harness.columns("shop", "t5") == nil)
        #expect(await server.columnQueries.filter { ($0.tables ?? []).contains("t5") }.count == 1, "and it is not asked for every minute")
        // A request for one of its tables is a question of its own.
        await harness.store.load(columns: [key("t5")], databases: []).value
        #expect(harness.columns("shop", "t5") != nil)
    }

    @Test func aServerThatRefusesEverythingIsAskedLittle() async {
        let server = CompletionSchemaServer(tables: ["shop": CompletionSchemaServer.numbered(3_000)])
        let harness = harness(server)
        harness.list((0..<3_000).map { "t\($0)" }, in: "shop")
        harness.publish("shop")
        await server.refuseColumns(refusal)
        harness.focus("shop", text: Self.naming(40))
        await harness.settle()
        for _ in 0..<5 { harness.requested("shop") }
        await harness.settle()
        #expect(await server.columnQueries.count == 2, "two in a row tell")
        await server.refuseColumns(nil)
        harness.now += SchemaCachePolicy.failureBackoff + 1
        harness.requested("shop")
        #expect(await harness.eventually { harness.columns("shop", "t39") != nil }, "tried again a minute later")
    }
}

/// Every query about an external catalog asks its remote metastore.
@Suite("Completion schema: external catalogs", .serialized)
@MainActor
struct CompletionExternalCatalogTests {
    private let server = CompletionSchemaServer(tables: ["lake.web": ["events": [column("event_time")], "pages": [column("url")]],
                                                         "shop": ["orders": [column("id")]]])
    private let events = TableKey(catalog: "lake", database: "web", table: "events")
    private let web = ServerDatabase(catalog: "lake", name: "web")

    private func harness() -> CompletionSchemaHarness {
        let harness = CompletionSchemaHarness(server)
        harness.store.setCatalogs([SQLText.defaultCatalog, "lake", "hive"])
        harness.setDatabases(["shop"])
        harness.list(["orders"], in: "shop")
        harness.publish("shop")
        harness.databaseLists["lake"] = ["web", "crm"]
        harness.list(["events", "pages"], in: "web", catalog: "lake")
        return harness
    }

    private func columnNames(_ harness: CompletionSchemaHarness, _ key: TableKey) -> [String]? {
        harness.snapshot("shop").columnsByTable[key]?.map(\.name)
    }

    @Test func aNamedCatalogLoadsItsDatabasesOnce() async {
        let harness = harness()
        for _ in 0..<3 { await harness.store.load(columns: [], databases: [], catalogs: ["LAKE"]).value }
        #expect(harness.catalogLoads == ["lake"])
        #expect(harness.snapshot("shop").databases(in: "lake") == ["web", "crm"])
        #expect(harness.listLoads.isEmpty, "no database of it is asked for")
        await harness.store.load(columns: [], databases: [], catalogs: ["nowhere"]).value
        #expect(harness.catalogLoads == ["lake"], "nor a catalog that is not listed")
    }

    @Test func aNamedTableLoadsThroughItsListsAndOnlyItsColumns() async {
        let harness = harness()
        await harness.store.load(columns: [events], databases: []).value
        #expect(harness.catalogLoads == ["lake"] && harness.listLoads == ["lake.web"], "the lists know the server's spelling")
        #expect(await server.columnQueries == [ColumnQuery(database: "lake.web", tables: ["events"])])
        #expect(columnNames(harness, events) == ["event_time"])
        #expect(columnNames(harness, TableKey(catalog: "lake", database: "web", table: "pages")) == nil)
    }

    // `FROM lake.web.ev|`: every key would ask the metastore for another table that does not exist.
    @Test func aHalfTypedTableIsNotAskedFor() async {
        let harness = harness()
        for typed in ["e", "ev", "eve"] {
            await harness.store.load(columns: [TableKey(catalog: "lake", database: "web", table: typed)], databases: []).value
        }
        #expect(await server.columnQueries.isEmpty)
        #expect(harness.listLoads == ["lake.web"])
    }

    @Test func aRefusingCatalogIsAskedOnceAMinute() async {
        let harness = harness()
        for _ in 0..<3 { await harness.store.load(columns: [], databases: [], catalogs: ["hive"]).value }
        #expect(harness.catalogLoads == ["hive"])
        harness.now += SchemaCachePolicy.failureBackoff + 1
        harness.databaseLists["hive"] = ["logs"]
        await harness.store.load(columns: [], databases: [], catalogs: ["hive"]).value
        #expect(harness.snapshot("shop").databases(in: "hive") == ["logs"])
    }

    @Test func theBackgroundNeverTouchesThem() async {
        let harness = harness()
        harness.store.setDatabases(["web", "crm"], in: "lake")
        harness.store.focus(on: web, text: "SELECT * FROM events JOIN lake.web.pages")
        await harness.settle()
        #expect(harness.listLoads.isEmpty, "not even the list of the tab's own database, before a name is wanted")
        // Views, and whatever else a metastore lists, are as remote as its tables.
        harness.objectLists[web.description] = CompletionSchemaHarness.tables(["events"], in: web, kind: .view)
            + CompletionSchemaHarness.tables(["pages"], in: web, kind: .table)
        harness.publish(web)
        for _ in 0..<3 { harness.store.requested(in: web.name, catalog: web.catalog) }
        await harness.settle()
        #expect(await server.columnQueries.isEmpty)
        #expect(await server.knowledgeReads == 0)
        // An external table named in an internal tab loads with its request only.
        harness.focus("shop", text: "SELECT * FROM lake.web.events")
        #expect(await harness.eventually { harness.columns("shop", "orders") != nil })
        await harness.settle()
        #expect(await server.columnQueries.allSatisfy { $0.database == "shop" })
    }

    @Test func nothingOfThemAges() async {
        let harness = harness()
        await harness.store.load(columns: [events], databases: []).value
        let queries = await server.columnQueries.count
        harness.now += SchemaCachePolicy.maxAge * 10
        harness.store.requested(in: web.name, catalog: web.catalog, text: "SELECT * FROM lake.web.events JOIN web.pages")
        await harness.settle()
        #expect(harness.listLoads == ["lake.web"])
        #expect(await server.columnQueries.count == queries)
        #expect(columnNames(harness, events) != nil)
    }

    @Test func refreshAsksAgainWhenNamedAgain() async {
        let harness = harness()
        await harness.store.load(columns: [events], databases: []).value
        harness.store.reset()
        #expect(harness.snapshot("shop").databases(in: "lake") == nil)
        #expect(harness.snapshot("shop").indexes[web.path] == nil)
        await harness.settle()
        #expect(harness.catalogLoads == ["lake"], "not before it is named")
        await harness.store.load(columns: [events], databases: []).value
        #expect(harness.catalogLoads == ["lake", "lake"])
        #expect(columnNames(harness, events) == ["event_time"])
    }

    @Test func aDroppedCatalogIsForgotten() async {
        let harness = harness()
        await harness.store.load(columns: [events], databases: []).value
        harness.store.setCatalogs([SQLText.defaultCatalog])
        let snapshot = harness.snapshot("shop")
        #expect(snapshot.databases(in: "lake") == nil && snapshot.indexes[web.path] == nil && snapshot.columnsByTable[events] == nil)
        #expect(snapshot.objects(in: "shop") != nil)
    }

    @Test func ddlInAnExternalCatalogReloadsItsListIfItIsKnown() async {
        let harness = harness()
        await harness.store.reloadList(of: web.path)
        #expect(harness.listLoads.isEmpty)
        await harness.store.load(columns: [events], databases: []).value
        let change = SchemaChange(sql: "ALTER TABLE events ADD COLUMN url STRING", currentCatalog: "lake", currentDatabase: "web")
        harness.store.schemaDidChange(change)
        await harness.store.reloadList(of: web.path)
        #expect(harness.listLoads == ["lake.web", "lake.web"])
        #expect(columnNames(harness, events) == nil)
    }

    @Test func aTabInAnExternalCatalogSeesItsOwnNames() async {
        let harness = harness()
        await harness.store.load(columns: [events], databases: []).value
        let snapshot = harness.store.snapshot(currentCatalog: "lake", currentDatabase: "web")
        #expect(snapshot.objects(in: "web")?.map(\.name) == ["events", "pages"])
        #expect(snapshot.columns(database: "web", table: "events")?.map(\.name) == ["event_time"])
        #expect(snapshot.databases == ["web", "crm"])
    }
}

@Suite("Completion schema: relationships", .serialized)
@MainActor
struct CompletionRelationshipTests {
    private let server = CompletionSchemaServer(tables: ["shop": ["orders": [column("id")], "customers": [column("id")]], "crm": ["leads": [column("id")]]])

    private func harness() -> CompletionSchemaHarness {
        let harness = CompletionSchemaHarness(server)
        harness.setDatabases(["shop", "crm"])
        harness.list(["orders", "customers"], in: "shop")
        harness.list(["leads"], in: "crm")
        harness.publish("shop")
        harness.publish("crm")
        return harness
    }

    private func inferred(_ confidence: Int) -> SchemaRelationship {
        SchemaRelationship(from: key("orders"), fromColumns: ["customer_id"], to: key("customers"), toColumns: ["id"], confidence: confidence)
    }

    private func relationships(_ harness: CompletionSchemaHarness, _ table: String) -> [SchemaRelationship]? {
        harness.snapshot("shop").relationshipsByTable[key(table)]
    }

    @Test func declaredAndKnownMergeUnderBothTables() async {
        await server.setKnown(KnownRelationships(file: nil, relationships: [inferred(60)]))
        let harness = harness()
        var orders = DatabaseObject(catalog: "default_catalog", database: "shop", name: "orders", kind: .table)
        orders.properties["foreign_key_constraints"] = "(customer_id) REFERENCES default_catalog.shop.customers(id);(lead_id) REFERENCES crm.leads(id)"
        harness.objectLists["shop"] = [orders] + CompletionSchemaHarness.tables(["customers"], in: ServerDatabase(name: "shop"))
        harness.publish("shop")
        harness.focus("shop")
        #expect(await harness.eventually { relationships(harness, "orders")?.count == 2 })
        await harness.settle()
        #expect(relationships(harness, "customers") == [inferred(100)], "the declared constraint wins over the inferred one")
        #expect(harness.snapshot("shop").relationshipsByTable[key("leads", in: "crm")]?.count == 1)
    }

    @Test func aChangedKnowledgeFileIsReadAgain() async {
        let harness = harness()
        harness.focus("shop")
        #expect(await harness.eventually { await server.knowledgeReads == 1 })
        await server.setKnown(KnownRelationships(file: nil, relationships: [inferred(60)]))
        for _ in 0..<10 { harness.requested("shop") }
        await harness.settle()
        #expect(await server.knowledgeReads == 1, "not looked at on every key")
        harness.now += CompletionRelationships.knowledgeCheckInterval
        harness.requested("shop")
        #expect(await harness.eventually { relationships(harness, "orders") == [inferred(60)] })
        await server.setKnown(KnownRelationships(file: nil, relationships: []))
        harness.now += CompletionRelationships.knowledgeCheckInterval
        harness.requested("shop")
        #expect(await harness.eventually { relationships(harness, "orders") == nil }, "rejected in the app, gone from completion")
    }

    @Test func anUnchangedReloadIsNoChange() async {
        await server.setKnown(KnownRelationships(file: nil, relationships: [inferred(60)]))
        let harness = harness()
        harness.focus("shop")
        #expect(await harness.eventually { relationships(harness, "orders") != nil })
        await harness.settle()
        let version = harness.store.version
        harness.now += CompletionRelationships.knowledgeCheckInterval
        harness.requested("shop")
        await harness.settle()
        #expect(harness.store.version == version)
    }
}

@Suite("Serial background work", .serialized)
@MainActor
struct SerialBackgroundWorkTests {
    private actor Gate {
        private var waiting: [CheckedContinuation<Void, Never>] = []
        private var isOpen = false
        func pass() async { if !isOpen { await withCheckedContinuation { waiting.append($0) } } }
        func open() {
            isOpen = true
            for continuation in waiting { continuation.resume() }
            waiting = []
        }
    }

    private func settle() async {
        for _ in 0..<20 {
            await Task.yield()
            try? await Task.sleep(for: .milliseconds(5))
        }
    }

    @Test func onePieceAtATimeAndOnlyTheNewestCounts() async {
        let work = SerialBackgroundWork()
        let gate = Gate()
        var log: [String] = []
        work.start { piece in
            log.append("a")
            await gate.pass()
            log.append(work.isCurrent(piece) ? "a goes on" : "a ends")
        }
        await settle()
        work.start { _ in log.append("b") }
        work.start { _ in log.append("c") }
        await settle()
        #expect(log == ["a"])
        #expect(work.isRunning)
        await gate.open()
        await settle()
        #expect(log == ["a", "a ends", "c"], "b was replaced before it began")
        #expect(!work.isRunning)
    }

    @Test func cancelledWhileQueuedItNeverBegins() async {
        let work = SerialBackgroundWork()
        let gate = Gate()
        var log: [String] = []
        work.start { _ in
            log.append("running")
            await gate.pass()
        }
        await settle()
        work.start { _ in log.append("queued") }
        work.cancel()
        #expect(!work.isRunning)
        await gate.open()
        await settle()
        #expect(log == ["running"])
        work.start { _ in log.append("later") }
        await settle()
        #expect(log == ["running", "later"], "cancelling blocks nothing that comes after")
        #expect(!work.isRunning)
    }

    @Test func cancelledWhileRunningItsStepIsCancelledOnceOrTwice() async {
        for times in 1...2 {
            let work = SerialBackgroundWork()
            let gate = Gate()
            var wasCancelled: Bool?
            var wentOn: Bool?
            work.start { piece in
                await gate.pass()
                wasCancelled = Task.isCancelled
                wentOn = work.isCurrent(piece)
            }
            await settle()
            for _ in 0..<times { work.cancel() }
            #expect(!work.isRunning)
            await gate.open()
            await settle()
            #expect(wasCancelled == true && wentOn == false)
        }
    }

    @Test func cancellingNothingIsHarmless() async {
        let work = SerialBackgroundWork()
        work.cancel()
        work.end()
        work.cancel()
        var log: [String] = []
        work.start { _ in log.append("a") }
        await settle()
        #expect(log == ["a"])
        #expect(!work.isRunning)
    }

    @Test func anEndedPieceIsNotRunningAndDoesNotBlockTheNext() async {
        let work = SerialBackgroundWork()
        let gate = Gate()
        var log: [String] = []
        work.start { _ in await gate.pass() }
        await settle()
        work.end()
        #expect(!work.isRunning)
        await gate.open()
        await settle()
        work.start { _ in log.append("next") }
        await settle()
        #expect(log == ["next"])
    }
}
